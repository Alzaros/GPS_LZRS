import 'dart:math' as math;

import '../geo.dart';
import 'offline_routing.dart';
import 'routing.dart';

/// A route made of small roads on one side of [via] and the fastest road on
/// the other.
class MixedRoute {
  final RouteResult route;
  final LatLon via;

  /// True for small roads first, then motorway.
  final bool calmFirst;

  /// Profile of the small-road part.
  final EngineProfile calm;
  const MixedRoute(this.route, this.via, this.calmFirst, this.calm);
}

/// Where the small roads meet the fast one, the time of the fast part and the
/// rank of this share among those tried.
typedef Junction = ({LatLon via, int fastSeconds, int index});

/// Finds mixes such as "small roads from Niort to Saintes, then the A10":
/// the longest small-road part that still fits the time allowed, at the
/// start of the trip and at its end.
class MixedRouteFinder {
  /// Below this much motorway on the fastest route, there is nothing to mix.
  static const minMotorwayMeters = 20000.0;

  /// Shares of the small-road route that are tried, longest first.
  static const _shares = [0.8, 0.75, 0.7, 0.65, 0.6, 0.55, 0.5, 0.45, 0.4, 0.35, 0.3, 0.25, 0.2, 0.15, 0.1];

  final OfflineRouter _engine;
  final EngineProfile _calm;
  final EngineProfile _fast;
  final double? heading;

  /// [calm] replaces the plain Chill profile for the small-road part.
  MixedRouteFinder(this._engine, {RouteAvoid avoid = const RouteAvoid(), this.heading, EngineProfile? calm})
      : _calm = calm ?? EngineProfile.chill.first.withAvoid(avoid.copyWith(motorways: true)),
        // The motorway part: this profile is as quick as Normal's or quicker
        // on real trips, with fewer kilometres.
        _fast = EngineProfile.balanced.withAvoid(avoid);

  /// Up to two mixes (small roads first, small roads last) within
  /// [limitSeconds] at legal speeds. [calm] is the small-road route when it
  /// is already known.
  Future<List<MixedRoute>> find(LatLon from, LatLon to, {required int limitSeconds, RouteResult? calm}) async {
    final base = calm ?? (await _engine.routes(from, to, _calm, heading: heading)).first;
    final out = <MixedRoute>[];
    for (final calmFirst in const [true, false]) {
      final m = await _longest(from, to, base, calmFirst, limitSeconds);
      if (m != null) out.add(m);
    }
    return out;
  }

  /// The longest small-road part of [base] (kept from its start with
  /// [calmFirst], else to its end) that fits [limitSeconds] with the fast
  /// road after or before it: where they meet, and the time of the fast part.
  /// The total grows with the share, though not quite evenly (it drops near a
  /// motorway entrance): one share in [_stride] is tried from the longest
  /// one, then those skipped just before the first that fits.
  Future<Junction?> farthest(LatLon from, LatLon to, RouteResult base, bool calmFirst, int limitSeconds) =>
      _known[(base, calmFirst, limitSeconds)] ??= _farthest(from, to, base, calmFirst, limitSeconds);

  final _known = <(RouteResult, bool, int), Future<Junction?>>{};

  Future<Junction?> _farthest(
      LatLon from, LatLon to, RouteResult base, bool calmFirst, int limitSeconds) async {
    Future<Junction?> at(int i) async {
      final share = _shares[i];
      final via = _pointAt(base, calmFirst ? share : 1 - share);
      try {
        final fast = (await _engine.routes(calmFirst ? via : from, calmFirst ? to : via, _fast, attributes: false))
            .first
            .travelTimeSeconds;
        return fast + base.travelTimeSeconds * share <= limitSeconds ? (via: via, fastSeconds: fast, index: i) : null;
      } on OfflineUnavailable {
        return null;
      }
    }

    for (var i = 0; i < _shares.length; i += _stride) {
      final fits = await at(i);
      if (fits == null) continue;
      for (var k = math.max(0, i - _stride + 1); k < i; k++) {
        final longer = await at(k);
        if (longer != null) return longer;
      }
      return fits;
    }
    // The last ones, when the shares do not end on a multiple.
    for (var i = (_shares.length - 1) ~/ _stride * _stride + 1; i < _shares.length; i++) {
      final fits = await at(i);
      if (fits != null) return fits;
    }
    return null;
  }

  static const _stride = 3;

  Future<MixedRoute?> _longest(
      LatLon from, LatLon to, RouteResult base, bool calmFirst, int limitSeconds) async {
    final start = await farthest(from, to, base, calmFirst, limitSeconds);
    if (start == null) return null;
    // The estimate may be a little short and some points make the route turn
    // back: try a few shorter shares.
    for (var i = start.index; i < math.min(start.index + 4, _shares.length); i++) {
      try {
        final via = _pointAt(base, calmFirst ? _shares[i] : 1 - _shares[i]);
        final route = await _build(from, to, via, calmFirst, const []);
        if (route != null && route.travelTimeSeconds <= limitSeconds) return MixedRoute(route, via, calmFirst, _calm);
      } on OfflineUnavailable {
        continue;
      }
    }
    return null;
  }

  static const _partShares = [1.0, 0.85, 0.7, 0.55, 0.4];

  /// Mixes keeping some of [part], a small-road route that starts at [from]
  /// ([calmFirst]) or ends at [to]: the longest one within [limitSeconds], or
  /// null.
  Future<MixedRoute?> along(LatLon from, LatLon to, RouteResult part, bool calmFirst,
      {required int limitSeconds}) async {
    final total = part.cumulated.last;
    for (final share in _partShares) {
      final kept = calmFirst ? sliceRoute(part, 0, total * share) : sliceRoute(part, total * (1 - share), total);
      if (kept == null) continue;
      final via = calmFirst ? kept.points.last : kept.points.first;
      final n = kept.points.length;
      try {
        // Go on in the direction of arrival, not back.
        final fast = (await _engine.routes(calmFirst ? via : from, calmFirst ? to : via, _fast,
                heading: calmFirst ? bearingDegrees(kept.points[n - 2], via) : heading,
                attributesWithin: limitSeconds - kept.travelTimeSeconds))
            .first;
        if (fast.majorRoadMeters == null) continue; // motorways unknown: it would look pretty
        final (first, second) = calmFirst ? (kept, fast) : (fast, kept);
        if (first.travelTimeSeconds + second.travelTimeSeconds > limitSeconds || turnsBack(first, second)) continue;
        final route = joinRoutes(first, second);
        return MixedRoute(route, via, calmFirst, _calm); // a shorter part holds less pretty road
      } on OfflineUnavailable {
        continue;
      }
    }
    return null;
  }

  /// [mix] again with the streets at [jams] left out of its fast part.
  Future<RouteResult> rebuild(LatLon from, LatLon to, MixedRoute mix, List<LatLon> jams) async {
    final r = await _build(from, to, mix.via, mix.calmFirst, jams);
    if (r == null) throw OfflineUnavailable('mix turns back');
    return r;
  }

  Future<RouteResult?> _build(LatLon from, LatLon to, LatLon via, bool calmFirst, List<LatLon> jams) async {
    final first = (await _engine.routes(from, via, calmFirst ? _calm : _fast,
            avoid: calmFirst ? const [] : jams, heading: heading))
        .first;
    // Go on in the direction of arrival, not back.
    final n = first.points.length;
    final second = (await _engine.routes(via, to, calmFirst ? _fast : _calm,
            avoid: calmFirst ? jams : const [], heading: bearingDegrees(first.points[n - 2], first.points[n - 1])))
        .first;
    return turnsBack(first, second) ? null : joinRoutes(first, second);
  }

  static LatLon _pointAt(RouteResult r, double share) {
    final target = r.cumulated.last * share;
    var i = 0;
    while (i < r.points.length - 1 && r.cumulated[i] < target) {
      i++;
    }
    return r.points[i];
  }
}

/// True when [second] drives more than about 800 m of the roads of [first].
bool turnsBack(RouteResult first, RouteResult second) {
  Set<(int, int)> cells(RouteResult r) {
    final out = <(int, int)>{};
    for (var i = 1; i < r.points.length; i++) {
      final a = r.points[i - 1], b = r.points[i];
      final n = math.max(1, ((r.cumulated[i] - r.cumulated[i - 1]) / 30).ceil());
      for (var k = 0; k <= n; k++) {
        out.add((
          ((a.lat + (b.lat - a.lat) * k / n) * 2000).round(), // about 55 m
          ((a.lon + (b.lon - a.lon) * k / n) * 1400).round(),
        ));
      }
    }
    return out;
  }

  return cells(second).intersection(cells(first)).length > 15;
}

/// [a] then [b], which starts where [a] ends, as one route. [between] is the
/// instruction for a stop where they meet: [b] may then start a little
/// further, on the other side of the street for example.
RouteResult joinRoutes(RouteResult a, RouteResult b, {Maneuver? between}) {
  final gap = distanceMeters(a.points.last, b.points.first);
  final apart = between != null && gap > 1;
  final offset = a.cumulated.last + (apart ? gap : 0);
  return RouteResult(
    label: a.label == b.label ? a.label : 'Balade',
    points: [...a.points, ...b.points.skip(apart ? 0 : 1)],
    travelTimeSeconds: a.travelTimeSeconds + b.travelTimeSeconds,
    trafficDelaySeconds: a.trafficDelaySeconds + b.trafficDelaySeconds,
    lengthMeters: a.lengthMeters + b.lengthMeters,
    motorwayMeters: a.motorwayMeters + b.motorwayMeters,
    hasToll: a.hasToll || b.hasToll,
    maneuvers: [
      // The joining point is not an arrival.
      for (final m in a.maneuvers)
        if (!m.maneuver.startsWith('ARRIVE')) m,
      ?between,
      // A roundabout under way where [b] starts may be entered elsewhere by [a].
      for (final m in b.maneuvers)
        (m.offsetMeters <= 0 ? m.withoutExit() : m)
            .moved((meters) => meters + offset, laterBy: a.travelTimeSeconds.toDouble()),
    ],
    traffic: [
      ...a.traffic,
      for (final t in b.traffic)
        TrafficSection(t.startMeters + offset, t.delaySeconds, t.kind,
            t.endMeters == null ? null : t.endMeters! + offset),
    ],
    speedLimits: [
      ...a.speedLimits,
      for (final l in b.speedLimits) SpeedLimitSection(l.startMeters + offset, l.endMeters + offset, l.kmh),
    ],
    motorwayRanges: [
      ...a.motorwayRanges,
      for (final r in b.motorwayRanges) (r.$1 + offset, r.$2 + offset),
    ],
    tollRanges: [
      ...a.tollRanges,
      for (final r in b.tollRanges) (r.$1 + offset, r.$2 + offset),
    ],
  )
    ..ownEngine = true
    ..liveTraffic = false
    ..majorRoadMeters = a.majorRoadMeters == null || b.majorRoadMeters == null
        ? null
        : a.majorRoadMeters! + b.majorRoadMeters!
    ..majorRanges = [
      ...a.majorRanges,
      for (final r in b.majorRanges) (r.$1 + offset, r.$2 + offset),
    ]
    ..primaryRanges = [
      ...a.primaryRanges,
      for (final r in b.primaryRanges) (r.$1 + offset, r.$2 + offset),
    ];
}
