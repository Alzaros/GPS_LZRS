import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../demo.dart';
import '../geo.dart';
import '../i18n.dart';
import 'mixed_route.dart';
import 'offline_routing.dart';
import 'signals.dart';
import 'traffic_jams.dart';

/// A guidance instruction (for the arrow + distance banner).
class Maneuver {
  final double offsetMeters;
  final String maneuver; // e.g. TURN_LEFT, ROUNDABOUT_RIGHT, KEEP_LEFT
  final String message;

  /// Roundabouts: which exit to take (1 = the first), null when unknown.
  final int? roundaboutExit;

  /// Roundabouts: where the exit is along the route, null when unknown. The
  /// instruction stays up until there: the exits are counted inside.
  final double? exitMeters;

  const Maneuver(this.offsetMeters, this.maneuver, this.message, {this.roundaboutExit, this.exitMeters});

  /// The same instruction on a route whose offsets are moved by [shift].
  Maneuver moved(double Function(double) shift) => Maneuver(shift(offsetMeters), maneuver, message,
      roundaboutExit: roundaboutExit, exitMeters: exitMeters == null ? null : shift(exitMeters!));
}

/// A slowed-down stretch (jam, accident, road works) along the route.
class TrafficSection {
  final double startMeters;
  final int delaySeconds;
  final String kind; // JAM, ROAD_WORK, ACCIDENT, ROAD_CLOSURE

  /// End of the slowed-down stretch, when known (drawn in red on the route).
  final double? endMeters;
  const TrafficSection(this.startMeters, this.delaySeconds, this.kind, [this.endMeters]);
}

/// Roads the driver ticked off for this trip.
class RouteAvoid {
  final bool tolls;
  final bool motorways;
  final bool ferries;
  const RouteAvoid({this.tolls = false, this.motorways = false, this.ferries = false});

  bool get any => tolls || motorways || ferries;

  RouteAvoid copyWith({bool? tolls, bool? motorways, bool? ferries}) => RouteAvoid(
        tolls: tolls ?? this.tolls,
        motorways: motorways ?? this.motorways,
        ferries: ferries ?? this.ferries,
      );

  /// TomTom Routing `avoid` values.
  List<String> get tomtom => [
        if (tolls) 'tollRoads',
        if (motorways) 'motorways',
        if (ferries) 'ferries',
      ];

  @override
  bool operator ==(Object other) =>
      other is RouteAvoid && other.tolls == tolls && other.motorways == motorways && other.ferries == ferries;

  @override
  int get hashCode => Object.hash(tolls, motorways, ferries);
}

/// Legal speed limit on a stretch of the route.
class SpeedLimitSection {
  final double startMeters;
  final double endMeters;
  final int kmh;
  const SpeedLimitSection(this.startMeters, this.endMeters, this.kmh);
}

class RouteResult {
  final String label;
  final List<LatLon> points;
  final List<double> cumulated;
  final int travelTimeSeconds;
  final int trafficDelaySeconds;
  final double lengthMeters;
  final double motorwayMeters;
  final bool hasToll;
  final List<Maneuver> maneuvers;
  final List<TrafficSection> traffic;
  final List<SpeedLimitSection> speedLimits;

  /// Motorway stretches as [start, end] meters from the route start.
  final List<(double, double)> motorwayRanges;

  /// Traffic lights / stop signs on the route (Rapide mode only, if known).
  ControlCount? controls;

  /// True when the road choice comes from the on-device engine (Valhalla),
  /// false for a TomTom route.
  bool ownEngine = false;

  /// False when [travelTimeSeconds] ignores live traffic (engine route that
  /// TomTom could not reconstruct). Such a time must not be compared with
  /// live-traffic times. [trafficIssue] says why, for display.
  bool liveTraffic = true;

  /// Meters on motorway, trunk or A../N.. roads (own engine only; null when
  /// unknown). Chill keeps the route with the least of it.
  double? majorRoadMeters;
  String? trafficIssue;

  RouteResult({
    required this.label,
    required this.points,
    required this.travelTimeSeconds,
    required this.trafficDelaySeconds,
    required this.lengthMeters,
    required this.motorwayMeters,
    required this.hasToll,
    required this.maneuvers,
    required this.traffic,
    this.speedLimits = const [],
    this.motorwayRanges = const [],
    List<double>? cumulated,
  }) : cumulated = cumulated ?? cumulativeDistances(points);

  double get motorwayShare => lengthMeters == 0 ? 0 : motorwayMeters / lengthMeters;

  bool isMotorwayAt(double alongMeters) =>
      motorwayRanges.any((r) => alongMeters >= r.$1 && alongMeters <= r.$2);

  /// Legal speed limit (km/h) at [alongMeters] from the start, if known.
  int? speedLimitAt(double alongMeters) {
    for (final s in speedLimits) {
      if (alongMeters >= s.startMeters && alongMeters <= s.endMeters) return s.kmh;
    }
    return null;
  }
}

class RoutingException implements Exception {
  final String message;
  RoutingException(this.message);
  @override
  String toString() => message;
}

/// Result of the small-roads choice: the chosen route plus the fastest one
/// for comparison.
class RoutePlan {
  final RouteResult chosen;
  final RouteResult fastest;

  /// Other distinct routes the driver can pick instead (Waze-style choice),
  /// best first. Only filled when asked (before departure).
  final List<RouteResult> alternatives;
  const RoutePlan(this.chosen, this.fastest, [this.alternatives = const []]);

  /// [chosen] then up to two different alternatives.
  List<RouteResult> get options =>
      distinctRoutes([chosen, ...alternatives]).take(3).toList();

  /// The same plan with [r] (one of [options]) as the chosen route.
  RoutePlan choose(RouteResult r) => identical(r, chosen)
      ? this
      : RoutePlan(r, fastest, [chosen, ...alternatives.where((a) => !identical(a, r))]);

  int get extraSeconds => chosen.travelTimeSeconds - fastest.travelTimeSeconds;
}

/// Route mode picked before each trip.
enum RouteMode {
  /// Minimal travel time with live traffic, any road; TomTom alternatives are
  /// compared and the route is recalculated every minute.
  fast('Rapide'),

  /// Balanced TomTom route (`routeType=eco`: time and fuel), live traffic.
  normal('Normal'),

  /// Small roads: least motorway within the accepted detour.
  chill('Chill');

  final String label;
  const RouteMode(this.label);

  static RouteMode fromName(String? name) =>
      RouteMode.values.firstWhere((m) => m.name == name, orElse: () => RouteMode.normal);
}

class RoutingService {
  /// A request that hangs (dead zone) must not block rerouting for minutes.
  static const requestTimeout = Duration(seconds: 20);

  /// Normal never takes more than this times Rapide's time (Alban: 15 %).
  static const normalMaxRatio = 1.15;

  final http.Client _client;

  /// Car's direction in degrees for the plan being computed, or null.
  double? _heading;

  /// Chill while driving: seconds left before the latest arrival accepted at
  /// departure, so the detour allowance is not granted again at each reroute.
  int? _arriveWithin;

  /// Roads to avoid for the plan being computed (set by [plan]).
  RouteAvoid _avoid = const RouteAvoid();

  /// Longest route allowed for the plan being computed: twice the shortest
  /// road distance (Alban: never double the kilometres to win a few
  /// minutes). Null when unknown.
  double? _maxLength;

  bool _fits(RouteResult r) => _maxLength == null || r.lengthMeters <= _maxLength!;

  /// [routes] within the distance cap, or all of them if none fits.
  List<RouteResult> _withinCap(List<RouteResult> routes) {
    final fitting = routes.where(_fits).toList();
    return fitting.isEmpty ? routes : fitting;
  }
  final SignalsService? _signals;
  final OfflineRouter? _offline;
  final TrafficJamsService? _jams;
  RoutingService([http.Client? client, SignalsService? signals, OfflineRouter? offline, TrafficJamsService? jams])
      : _client = client ?? http.Client(),
        _signals = signals,
        _offline = offline,
        _jams = jams;

  /// The three modes at once, before departure: 3 routes per mode (9 in
  /// all), so switching mode is instant. Each mode uses its own [avoidFor]
  /// (Chill: no motorway by default). A mode that fails is left out; if all
  /// fail, the error of [mode] is thrown.
  Future<Map<RouteMode, RoutePlan>> planAll(
    LatLon from,
    LatLon to, {
    required RouteMode mode,
    required int maxDetourMinutes,
    required RouteAvoid Function(RouteMode) avoidFor,
  }) async {
    final errors = <RouteMode, Object>{};
    final plans = await Future.wait([
      for (final m in RouteMode.values)
        // A separate service per mode: plan() keeps per-request state.
        RoutingService(_client, _signals, _offline, _jams)
            .plan(from, to, mode: m, maxDetourMinutes: maxDetourMinutes, alternatives: true, avoid: avoidFor(m))
            .then<RoutePlan?>((p) => p, onError: (Object e) {
          errors[m] = e;
          return null;
        }),
    ]);
    final out = <RouteMode, RoutePlan>{
      for (var i = 0; i < RouteMode.values.length; i++)
        if (plans[i] != null) RouteMode.values[i]: plans[i]!,
    };
    if (out.isEmpty) throw errors[mode] ?? errors.values.first;
    final fast = out[RouteMode.fast], normal = out[RouteMode.normal];
    if (fast != null && normal != null) {
      out[RouteMode.fast] =
          neverSlowerThan(fast, normal, sameRules: avoidFor(RouteMode.fast) == avoidFor(RouteMode.normal));
    }
    return separateModes(out);
  }

  /// Plans a route.
  ///
  /// See [RouteMode]. When the app ships routing tiles covering both points,
  /// the on-device engine chooses the roads and TomTom only adds live traffic
  /// (travel time, jams, speed limits) to the chosen routes; elsewhere, or if
  /// the engine fails, TomTom routing is used as before.
  ///
  /// In [RouteMode.chill], small-road routes and mixes of small roads and
  /// motorway are computed, within [maxDetourMinutes] of the real fastest
  /// route, motorway included. Travel times always use legal speeds, traffic
  /// included.
  ///
  /// While driving, [heading] is the car's direction in degrees, and
  /// [arriveWithinSeconds] what is left of Chill's time allowance.
  Future<RoutePlan> plan(
    LatLon from,
    LatLon to, {
    required RouteMode mode,
    required int maxDetourMinutes,
    bool alternatives = false,
    RouteAvoid avoid = const RouteAvoid(),
    double? heading,
    int? arriveWithinSeconds,
  }) async {
    if (Demo.enabled) return Demo.plan(from, to, mode, alternatives: alternatives, avoid: avoid);
    _avoid = avoid;
    _heading = heading;
    _arriveWithin = arriveWithinSeconds;
    _maxLength = null;
    final offline = _offline;
    RoutePlan? noTraffic;
    if (offline != null && await offline.isAvailable()) {
      try {
        final own = await _planOwnEngine(offline, from, to, mode, maxDetourMinutes, alternatives, avoid);
        // Alban wants live-traffic times only: an engine route TomTom could
        // not put traffic on is kept for offline use, TomTom is tried first.
        // The other choices offered must have live traffic too.
        if (own.chosen.liveTraffic) {
          return RoutePlan(own.chosen, own.fastest,
              own.alternatives.where((r) => r.liveTraffic).toList());
        }
        noTraffic = own;
      } on OfflineUnavailable {
        // Outside the installed region: TomTom below.
      } catch (e, st) {
        // Never leave the driver without a route because of our engine.
        debugPrint('Own engine failed, TomTom fallback: $e\n$st');
      }
    }
    if (noTraffic == null) return _planTomTom(from, to, mode, maxDetourMinutes, alternatives);
    try {
      return await _planTomTom(from, to, mode, maxDetourMinutes, alternatives);
    } catch (_) {
      return noTraffic; // TomTom unreachable: our route with legal-speed times
    }
  }

  Future<RoutePlan> _planTomTom(
      LatLon from, LatLon to, RouteMode mode, int maxDetourMinutes, bool alternatives) async {
    if (mode == RouteMode.normal) {
      final routes = await _routes(from, to,
          label: 'Normal', routeType: 'eco', alternatives: alternatives ? 2 : 0);
      return RoutePlan(routes.first, routes.first, routes.skip(1).toList());
    }
    if (mode == RouteMode.fast) {
      final routes = _withinCap(await _routes(from, to, label: 'Rapide', routeType: 'fastest', alternatives: 3));
      final best = await _pickFastest(routes);
      return RoutePlan(best, best, _others(routes, best));
    }
    if (maxDetourMinutes <= 0) {
      final routes = await _routes(from, to,
          label: 'Chill', routeType: 'fastest', alternatives: alternatives ? 2 : 0);
      return RoutePlan(routes.first, routes.first, routes.skip(1).toList());
    }
    // The detour is measured against the real fastest route, motorway
    // included even when it is ticked off.
    final fastest = await _route(from, to, label: 'Rapide', routeType: 'fastest', allowMotorways: true);
    final limit = _chillLimit(fastest, maxDetourMinutes);

    // Chill choices only come from small-road variants: the fastest route
    // is the reference for the detour slider, not a choice (it is Rapide's).
    final variants = await Future.wait([
      _tryRoutes(from, to, label: 'Chill', routeType: 'thrilling'),
      _tryRoutes(from, to,
          label: 'Chill', routeType: 'fastest', extraAvoid: ['motorways'], alternatives: alternatives ? 2 : 0),
      _tryRoutes(from, to,
          label: 'Chill', routeType: 'thrilling', extraAvoid: ['motorways']),
    ]);
    final candidates = distinctRoutes([for (final v in variants) ...v]);
    if (candidates.isEmpty) {
      if (!_avoid.motorways) return RoutePlan(fastest, fastest);
      return RoutePlan(await _route(from, to, label: 'Chill', routeType: 'fastest'), fastest);
    }
    final ordered = chillOrder(_withinCap(candidates), limit);
    // Nothing within the slider: the fastest, unless motorways are ticked off.
    if (jamAwareSeconds(ordered.first) > limit && !_avoid.motorways) return RoutePlan(fastest, fastest, ordered);
    return RoutePlan(ordered.first, fastest, ordered.skip(1).toList());
  }

  /// Latest Chill time (jams counted double): the slider on top of the
  /// fastest route, or what is left of it while driving.
  int _chillLimit(RouteResult fastest, int maxDetourMinutes) {
    final quickest = jamAwareSeconds(fastest);
    final limit = quickest + maxDetourMinutes * 60;
    final left = _arriveWithin;
    return left == null ? limit : left.clamp(quickest, limit);
  }

  /// [all] without [chosen], best live time first (jams counted double).
  List<RouteResult> _others(List<RouteResult> all, RouteResult chosen) =>
      distinctRoutes([chosen, ...all.where((r) => !identical(r, chosen) && _fits(r))
            .toList()..sort((a, b) => jamAwareSeconds(a).compareTo(jamAwareSeconds(b)))])
          .skip(1)
          .toList();

  /// Same modes as [plan], with roads chosen by the on-device engine.
  /// Throws [OfflineUnavailable] when the engine cannot route these points.
  Future<RoutePlan> _planOwnEngine(
      OfflineRouter engine, LatLon from, LatLon to, RouteMode mode, int maxDetourMinutes,
      [bool alternatives = false, RouteAvoid avoid = const RouteAvoid()]) async {
    final shortest = await _tryEngine(engine, from, to, EngineProfile.shortestDistance.withAvoid(avoid));
    _maxLength = shortest == null ? null : shortest.lengthMeters * 2;
    switch (mode) {
      case RouteMode.normal:
        return _planNormal(engine, from, to, alternatives, avoid);

      case RouteMode.fast:
        final ownRaws = await _fastestRaws(engine, from, to, avoid, alternates: alternatives ? 2 : 0);
        final ownRaw = ownRaws.first;
        final ownAlternates = await Future.wait(ownRaws.skip(1).take(alternatives ? 3 : 0).map(_withTraffic));
        final results = await Future.wait([
          _withTraffic(ownRaw),
          _avoidingJams(engine, from, to, ownRaw, EngineProfile.fastest.withAvoid(avoid)),
          // TomTom's own live-traffic alternatives compete with ours.
          _routes(from, to, label: 'Rapide', routeType: 'fastest', alternatives: 2)
              .then<List<RouteResult>?>((r) => r, onError: (_) => null),
        ]);
        final candidates = [
          results[0] as RouteResult,
          if (results[1] != null) results[1] as RouteResult,
          ...ownAlternates,
          ...?(results[2] as List<RouteResult>?),
        ];
        final pool = _withinCap(candidates);
        final best = await _pickFastest(pool);
        return RoutePlan(best, best, _others(pool, best));

      case RouteMode.chill:
        return _planChill(engine, from, to, maxDetourMinutes, alternatives, avoid);
    }
  }

  /// Our fastest routes, quickest first. `use_highways: 1` favours
  /// motorways even when they are slower, and the engine's costs are not
  /// exactly its times: the neutral and Normal profiles compete too.
  Future<List<RouteResult>> _fastestRaws(OfflineRouter engine, LatLon from, LatLon to, RouteAvoid avoid,
      {int alternates = 0}) async {
    final profile = EngineProfile.fastest.withAvoid(avoid);
    final main = await _tryEngineAll(
        engine, from, to, alternates > 0 ? profile.withAlternates(alternates) : profile);
    final others = [
      for (final p in const [EngineProfile.fastestNeutral, EngineProfile.normal])
        ...await _tryEngineAll(engine, from, to, p.withAvoid(avoid)),
    ];
    final best = [...main.take(1), ...others]
      ..sort((a, b) => a.travelTimeSeconds.compareTo(b.travelTimeSeconds));
    if (best.isEmpty) throw OfflineUnavailable('no route');
    return distinctRoutes([...best, ...main.skip(1)]);
  }

  /// Normal: fewer toll motorways and kilometres than Rapide, but never more
  /// than [normalMaxRatio] times its live time.
  Future<RoutePlan> _planNormal(
      OfflineRouter engine, LatLon from, LatLon to, bool alternatives, RouteAvoid avoid) async {
    final fastRaw = (await _fastestRaws(engine, from, to, avoid)).first;
    final profiles = [EngineProfile.normalFewerTolls.withAvoid(avoid), EngineProfile.normal.withAvoid(avoid)];
    final legalCap = fastRaw.travelTimeSeconds * normalMaxRatio;
    var raw = fastRaw;
    var profile = EngineProfile.fastest.withAvoid(avoid);
    final spare = <RouteResult>[];
    for (final p in profiles) {
      final asked = alternatives && identical(p, profiles.last) ? p.withAlternates(2) : p;
      for (final (i, r) in (await _tryEngineAll(engine, from, to, asked)).indexed) {
        if (r.travelTimeSeconds > legalCap) continue;
        if (i == 0 && identical(raw, fastRaw)) {
          raw = r;
          profile = p;
        } else {
          spare.add(r);
        }
      }
    }
    final fastLive = _withTraffic(fastRaw);
    final fastest = await fastLive;
    var normal = sameRoute(raw, fastRaw) || identical(raw, fastRaw) ? fastest : await _withTraffic(raw);
    int cap() => (jamAwareSeconds(fastest) * normalMaxRatio).round();
    if (!identical(normal, fastest) && fastest.liveTraffic && (!normal.liveTraffic || jamAwareSeconds(normal) > cap())) {
      normal = fastest;
      profile = EngineProfile.fastest.withAvoid(avoid);
    }
    normal = await _bypassJamsOn(engine, from, to, normal, profile);
    if (!alternatives) return RoutePlan(normal, fastest);

    // Before departure only: our alternates, a little of small roads within
    // the same cap, then TomTom's eco routes to fill up to 3 choices.
    final mixes = avoid.motorways
        ? const <MixedRoute>[]
        : await _mixes(engine, from, to, fastRaw, (fastRaw.travelTimeSeconds * (normalMaxRatio - 1)).round(), avoid);
    final own = await Future.wait(
        distinctRoutes([raw, fastRaw, ...spare.take(2), for (final m in mixes) m.route]).skip(1).take(4).map(
            (r) => identical(r, fastRaw) ? fastLive : _withTraffic(r)));
    final tomtom = await _routes(from, to, label: 'Normal', routeType: 'eco', alternatives: 2)
        .then<List<RouteResult>>((r) => r, onError: (_) => const <RouteResult>[]);
    bool ok(RouteResult r) => jamAwareSeconds(r) <= cap();
    return RoutePlan(normal, fastest,
        [..._others(own.where(ok).toList(), normal), ..._others(tomtom.where(ok).toList(), normal)]);
  }

  /// Chill: small roads within the detour slider, measured against the real
  /// fastest route. When a trip on small roads only is too long, a mix is
  /// chosen: small roads first then motorway, or the reverse.
  Future<RoutePlan> _planChill(OfflineRouter engine, LatLon from, LatLon to, int maxDetourMinutes,
      bool alternatives, RouteAvoid avoid) async {
    final fastRaw =
        (await _fastestRaws(engine, from, to, avoid.copyWith(motorways: false))).first;
    if (maxDetourMinutes <= 0 && !avoid.motorways) {
      final fastest = await _bypassJams(engine, from, to, fastRaw, EngineProfile.fastest.withAvoid(avoid));
      if (!alternatives) return RoutePlan(fastest, fastest);
      final others = await _routes(from, to, label: 'Rapide', routeType: 'fastest', alternatives: 2)
          .then<List<RouteResult>>((r) => r, onError: (_) => const <RouteResult>[]);
      return RoutePlan(fastest, fastest, _others(others, fastest));
    }
    // Small-road routes never use motorways; those are for the mixes.
    final calmAvoid = avoid.copyWith(motorways: true);
    final profiles = [
      for (final (i, p) in EngineProfile.chill.indexed)
        i == 0 && alternatives ? p.withAvoid(calmAvoid).withAlternates(2) : p.withAvoid(calmAvoid),
    ];
    final variants = await Future.wait([for (final p in profiles) _tryEngineAll(engine, from, to, p)]);
    final profileOf = <RouteResult, EngineProfile>{
      for (var i = 0; i < profiles.length; i++)
        for (final r in variants[i]) r: profiles[i].withAlternates(0),
    };
    // The main routes before the alternates, to spare TomTom requests.
    final calmRaws = distinctRoutes([
      for (final v in variants) ...v.take(1),
      for (final v in variants) ...v.skip(1),
    ]).take(alternatives ? 4 : 3).toList();

    final fastest = await _withTraffic(fastRaw);
    final limit = _chillLimit(fastest, maxDetourMinutes);
    final mixes = avoid.motorways
        ? const <MixedRoute>[]
        : await _mixes(engine, from, to, fastRaw, limit - jamAwareSeconds(fastest), avoid,
            calm: calmRaws.isEmpty ? null : calmRaws.first);

    final calm = await Future.wait(calmRaws.map(_withTraffic));
    final mixed = await Future.wait(mixes.map((m) => _withTraffic(m.route)));
    bool within(RouteResult r) => jamAwareSeconds(r) <= limit && _fits(r);
    RouteResult? best(List<RouteResult> l) {
      final ok = l.where(within).toList()..sort((a, b) => chillScore(a).compareTo(chillScore(b)));
      return ok.isEmpty ? null : ok.first;
    }

    // Small roads all the way when they fit the slider, else the mix.
    var small = best(calm);
    final mix = small == null ? best(mixed) : null;
    if (small == null && avoid.motorways) {
      // Motorways ticked off: too slow for the slider, but it is what was asked.
      if (calm.isEmpty) throw OfflineUnavailable('no route without motorway');
      small = _withinCap(calm).reduce((a, b) => jamAwareSeconds(b) < jamAwareSeconds(a) ? b : a);
    }
    final picked = small ?? mix ?? fastest;
    final RouteResult chosen;
    if (small != null) {
      chosen = await _bypassJamsOn(
          engine, from, to, small, profileOf[calmRaws[calm.indexOf(small)]] ?? profiles.first);
    } else if (mix != null) {
      chosen = await _bypassJamsOnMix(engine, from, to, mix, mixes[mixed.indexOf(mix)], avoid);
    } else {
      chosen = await _bypassJamsOn(engine, from, to, fastest, EngineProfile.fastest.withAvoid(avoid));
    }
    final others = [...calm, ...mixed]
        .where((r) => !identical(r, picked) && !identical(r, chosen) && _fits(r))
        .toList();
    return RoutePlan(chosen, fastest, chillOrder(others, limit));
  }

  /// Mixes of small roads and motorway costing at most [extraSeconds] more
  /// than [fastRaw] at legal speeds. None when the fastest route has no real
  /// motorway stretch.
  Future<List<MixedRoute>> _mixes(OfflineRouter engine, LatLon from, LatLon to, RouteResult fastRaw,
      int extraSeconds, RouteAvoid avoid, {RouteResult? calm}) async {
    if (fastRaw.motorwayMeters < MixedRouteFinder.minMotorwayMeters || extraSeconds < 120) return const [];
    try {
      return await MixedRouteFinder(engine, avoid: avoid, heading: _heading)
          .find(from, to, limitSeconds: fastRaw.travelTimeSeconds + extraSeconds, calm: calm);
    } on OfflineUnavailable {
      return const [];
    }
  }

  /// [_bypassJamsOn] for a mix: only its motorway part is looked at again,
  /// so the small roads stay.
  Future<RouteResult> _bypassJamsOnMix(OfflineRouter engine, LatLon from, LatLon to, RouteResult route,
      MixedRoute mix, RouteAvoid avoid) async {
    final jamsService = _jams;
    if (route.trafficDelaySeconds < 60 || jamsService == null || Config.tomtomKey.isEmpty) return route;
    try {
      final jams = jamExclusions(await jamsService.around(route.points), route.points);
      if (jams.isEmpty) return route;
      final raw = await MixedRouteFinder(engine, avoid: avoid, heading: _heading).rebuild(from, to, mix, jams);
      final r = await _withTraffic(raw);
      return identical(r, raw) ? route : _better(route, r);
    } catch (_) {
      return route;
    }
  }

  /// What is left of [route] from [along] meters, with live traffic: same
  /// roads, fresh time and jams. Null when TomTom cannot tell (no network).
  Future<RouteResult?> refresh(RouteResult route, double along) async {
    if (Demo.enabled) return null;
    final own = route.ownEngine;
    final rest = remainingRoute(route, along);
    if (rest == null) return null;
    final r = await _withTraffic(rest);
    return r.liveTraffic ? (r..ownEngine = own) : null;
  }

  /// [raw] with live traffic, or its jam-avoiding variant when that one is
  /// better by [jamAwareSeconds].
  Future<RouteResult> _bypassJams(
      OfflineRouter engine, LatLon from, LatLon to, RouteResult raw, EngineProfile profile) async {
    final results = await Future.wait([_withTraffic(raw), _avoidingJams(engine, from, to, raw, profile)]);
    return _better(results[0]!, results[1]);
  }

  /// Same as [_bypassJams] for a route that already has live traffic: only
  /// looks for a detour when it is actually slowed down.
  Future<RouteResult> _bypassJamsOn(
      OfflineRouter engine, LatLon from, LatLon to, RouteResult route, EngineProfile profile) async {
    if (route.trafficDelaySeconds < 60) return route;
    return _better(route, await _avoidingJams(engine, from, to, route, profile));
  }

  RouteResult _better(RouteResult main, RouteResult? detour) =>
      detour != null && _fits(detour) && jamAwareSeconds(detour) < jamAwareSeconds(main) ? detour : main;

  /// Our route again with the same [profile], with the streets that TomTom
  /// reports as jammed or closed along [main] left out, so small empty
  /// streets around a jam get a chance. Its live travel time (TomTom) then
  /// decides. Null when there is no jam on [main] or no live travel time.
  Future<RouteResult?> _avoidingJams(
      OfflineRouter engine, LatLon from, LatLon to, RouteResult main, EngineProfile profile) async {
    final jamsService = _jams;
    if (jamsService == null || Config.tomtomKey.isEmpty) return null;
    try {
      final avoid = jamExclusions(await jamsService.around(main.points), main.points);
      if (avoid.isEmpty) return null;
      final raw = (await engine.routes(from, to, profile, avoid: avoid, heading: _heading)).first;
      final r = await _withTraffic(raw);
      // Without live traffic, its legal-speed time cannot be compared fairly.
      return identical(r, raw) ? null : r;
    } catch (_) {
      return null;
    }
  }

  Future<List<RouteResult>> _tryEngineAll(OfflineRouter engine, LatLon from, LatLon to, EngineProfile p) async {
    try {
      return await engine.routes(from, to, p, heading: _heading);
    } on OfflineUnavailable {
      return const [];
    }
  }

  Future<RouteResult?> _tryEngine(OfflineRouter engine, LatLon from, LatLon to, EngineProfile p) async {
    try {
      return (await engine.routes(from, to, p)).first;
    } on OfflineUnavailable {
      return null;
    }
  }

  /// Keeps the roads of [own] and asks TomTom for live travel time, jams,
  /// speed limits and guidance along exactly those roads (route
  /// reconstruction from supporting points). Without a key or a connection,
  /// [own] is returned unchanged with legal-speed times.
  Future<RouteResult> _withTraffic(RouteResult own) async {
    own.ownEngine = true;
    own.liveTraffic = false;
    if (Config.tomtomKey.isEmpty) {
      own.trafficIssue = 'no key';
      return own;
    }
    if (own.points.length < 2) return own;
    try {
      final r = await _reconstruct(own);
      // A reconstruction that drifts far from our roads is not trusted.
      if ((r.lengthMeters - own.lengthMeters).abs() > own.lengthMeters * 0.10 + 300) {
        own.trafficIssue = 'reconstruction ${(r.lengthMeters / 1000).toStringAsFixed(1)} km '
            'vs ${(own.lengthMeters / 1000).toStringAsFixed(1)} km';
        return own;
      }
      final out = r.speedLimits.isEmpty && own.speedLimits.isNotEmpty
          ? RouteResult(
              label: r.label,
              points: r.points,
              travelTimeSeconds: r.travelTimeSeconds,
              trafficDelaySeconds: r.trafficDelaySeconds,
              lengthMeters: r.lengthMeters,
              motorwayMeters: r.motorwayMeters,
              hasToll: r.hasToll,
              maneuvers: r.maneuvers.isEmpty ? own.maneuvers : r.maneuvers,
              traffic: r.traffic,
              speedLimits: own.speedLimits,
              motorwayRanges: r.motorwayRanges,
            )
          : r;
      return out
        ..ownEngine = true
        ..liveTraffic = true
        ..majorRoadMeters = own.majorRoadMeters;
    } catch (e) {
      own.trafficIssue = '$e';
      return own;
    }
  }

  Future<RouteResult> _reconstruct(RouteResult own) async {
    final from = own.points.first, to = own.points.last;
    final locations = '${from.lat},${from.lon}:${to.lat},${to.lon}';
    final body = jsonEncode({
      'supportingPoints': [
        for (final p in thinPoints(own.points, own.cumulated, maxPoints: 1500))
          {'latitude': p.lat, 'longitude': p.lon},
      ],
    });
    final uri = Uri.https('api.tomtom.com', '/routing/1/calculateRoute/$locations/json', {
      'key': [Config.tomtomKey],
      'travelMode': ['car'],
      'traffic': ['true'],
      'sectionType': ['motorway', 'traffic', 'toll', 'speedLimit'],
      'instructionsType': ['text'],
      'language': [L10n.tomtomLanguage],
    });
    const headers = {'Content-Type': 'application/json'};
    var res = await _client.post(uri, headers: headers, body: body).timeout(Config.httpTimeout);
    // Same fallback as _routes: some keys only have the Orbis API.
    if (res.statusCode == 403 || res.statusCode == 404) {
      final orbis = Uri.https('api.tomtom.com', '/maps/orbis/routing/calculateRoute/$locations/json', {
        ...uri.queryParametersAll,
        'apiVersion': ['2'],
        'traffic': ['live'],
      });
      res = await _client.post(orbis, headers: headers, body: body).timeout(Config.httpTimeout);
    }
    if (res.statusCode != 200) throw RoutingException('Route reconstruction failed (HTTP ${res.statusCode}).');
    return _parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>, own.label).first;
  }

  /// Rapide mode: compares alternatives on live travel time (minutes in
  /// jams counted double, see [jamAwareSeconds]) plus a small
  /// penalty per traffic light and stop sign, so a route that is 1 min
  /// shorter on paper but crosses many lights loses to a smoother one.
  Future<RouteResult> _pickFastest(List<RouteResult> all) async {
    // A legal-speed time (no traffic) would beat any jammed live time unfairly.
    final live = all.where((r) => r.liveTraffic).toList();
    final routes = live.isEmpty ? all : live;
    routes.sort((a, b) => jamAwareSeconds(a).compareTo(jamAwareSeconds(b)));
    final signals = _signals;
    if (signals == null || routes.length < 2) return routes.first;
    List<ControlCount>? counts;
    try {
      counts = await signals.count([for (final r in routes) r.points]);
    } catch (_) {
      counts = null; // Overpass unreachable: live time alone
    }
    if (counts == null) return routes.first;
    for (var i = 0; i < routes.length; i++) {
      routes[i].controls = counts[i];
    }
    int score(RouteResult r) => jamAwareSeconds(r) + (r.controls?.penaltySeconds ?? 0);
    return (routes..sort((a, b) => score(a).compareTo(score(b)))).first;
  }

  Future<List<RouteResult>> _tryRoutes(LatLon from, LatLon to,
      {required String label, required String routeType, List<String> extraAvoid = const [], int alternatives = 0}) async {
    try {
      return await _routes(from, to,
          label: label, routeType: routeType, extraAvoid: extraAvoid, alternatives: alternatives);
    } catch (_) {
      return const []; // e.g. route > 900 km in thrilling mode
    }
  }

  Future<RouteResult> _route(LatLon from, LatLon to,
          {required String label, required String routeType, bool allowMotorways = false}) async =>
      (await _routes(from, to, label: label, routeType: routeType, allowMotorways: allowMotorways)).first;

  /// Main route and alternatives, sorted by travel time (traffic included).
  Future<List<RouteResult>> _routes(LatLon from, LatLon to,
      {required String label,
      required String routeType,
      List<String> extraAvoid = const [],
      bool allowMotorways = false,
      int alternatives = 0}) async {
    if (Config.tomtomKey.isEmpty) {
      throw RoutingException(tr('Clé TomTom manquante : ajoute-la dans les réglages.', 'TomTom key missing: add it in the settings.'));
    }
    final locations = '${from.lat},${from.lon}:${to.lat},${to.lon}';
    final avoid = {'unpavedRoads', ...extraAvoid, ..._avoid.copyWith(motorways: allowMotorways ? false : null).tomtom}.toList();
    final common = <String, List<String>>{
      'key': [Config.tomtomKey],
      'routeType': [routeType],
      'travelMode': ['car'],
      'avoid': avoid,
      'sectionType': ['motorway', 'traffic', 'toll', 'speedLimit'],
      if (_heading != null) 'vehicleHeading': ['${_heading!.round() % 360}'],
      if (alternatives > 0) 'maxAlternatives': ['$alternatives'],
    };

    // 1) Classic Routing API: also returns guidance instructions.
    final classic = Uri.https('api.tomtom.com', '/routing/1/calculateRoute/$locations/json', {
      ...common,
      'traffic': ['true'],
      'instructionsType': ['text'],
      'language': [L10n.tomtomLanguage],
    });
    var res = await _client.get(classic).timeout(Config.httpTimeout);

    // 2) Fall back to the Orbis API if the key only has access to it.
    if (res.statusCode == 403 || res.statusCode == 404) {
      final orbis = Uri.https('api.tomtom.com', '/maps/orbis/routing/calculateRoute/$locations/json', {
        ...common,
        'apiVersion': ['2'],
        'traffic': ['live'],
      });
      res = await _client.get(orbis).timeout(Config.httpTimeout);
    }
    if (res.statusCode != 200) {
      throw RoutingException(tr('Calcul impossible (${res.statusCode}).', 'Route calculation failed (${res.statusCode}).'));
    }
    return _parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>, label);
  }

  List<RouteResult> _parse(Map<String, dynamic> json, String label) {
    final routes = json['routes'] as List? ?? const [];
    if (routes.isEmpty) throw RoutingException(tr('Aucun trajet trouvé.', 'No route found.'));
    final parsed = [for (final r in routes) _parseRoute(r as Map<String, dynamic>, label)]
      ..sort((a, b) => a.travelTimeSeconds.compareTo(b.travelTimeSeconds));
    return parsed;
  }

  RouteResult _parseRoute(Map<String, dynamic> route, String label) {
    final summary = route['summary'] as Map<String, dynamic>;

    final points = <LatLon>[];
    for (final leg in route['legs'] as List) {
      for (final p in (leg as Map)['points'] as List) {
        points.add(LatLon((p['latitude'] as num).toDouble(), (p['longitude'] as num).toDouble()));
      }
    }
    final cumulated = cumulativeDistances(points);
    double at(int i) => cumulated[i.clamp(0, cumulated.length - 1)];

    var motorway = 0.0;
    var hasToll = false;
    final traffic = <TrafficSection>[];
    final speedLimits = <SpeedLimitSection>[];
    final motorwayRanges = <(double, double)>[];
    for (final s in (route['sections'] as List? ?? const [])) {
      final m = s as Map<String, dynamic>;
      final type = (m['sectionType'] as String? ?? '').toUpperCase();
      final start = (m['startPointIndex'] as num?)?.toInt() ?? 0;
      final end = (m['endPointIndex'] as num?)?.toInt() ?? start;
      switch (type) {
        case 'MOTORWAY':
          motorway += at(end) - at(start);
          motorwayRanges.add((at(start), at(end)));
        case 'TOLL_ROAD':
        case 'TOLL':
          hasToll = true;
        case 'TRAFFIC':
          traffic.add(TrafficSection(
            at(start),
            (m['delayInSeconds'] as num?)?.toInt() ?? 0,
            (m['simpleCategory'] as String? ?? 'JAM').toUpperCase(),
            at(end),
          ));
        case 'SPEED_LIMIT':
        case 'SPEEDLIMIT':
          final kmh = (m['maxSpeedLimitInKmh'] as num?)?.toInt();
          if (kmh != null) speedLimits.add(SpeedLimitSection(at(start), at(end), kmh));
      }
    }

    final maneuvers = <Maneuver>[];
    final guidance = route['guidance'] as Map<String, dynamic>?;
    for (final i in (guidance?['instructions'] as List? ?? const [])) {
      final m = i as Map<String, dynamic>;
      final offset = (m['routeOffsetInMeters'] as num?)?.toDouble() ?? 0;
      final name = (m['maneuver'] as String? ?? '').toUpperCase();
      final ring = name.startsWith('ROUNDABOUT');
      final exit = ring ? (m['roundaboutExitNumber'] as num?)?.toInt() : null;
      maneuvers.add(Maneuver(
        offset,
        name,
        m['message'] as String? ?? '',
        roundaboutExit: exit != null && exit > 0 ? exit : null,
        exitMeters: ring ? roundaboutEnd(points, cumulated, offset) : null,
      ));
    }

    return RouteResult(
      label: label,
      points: points,
      travelTimeSeconds: (summary['travelTimeInSeconds'] as num).toInt(),
      trafficDelaySeconds: (summary['trafficDelayInSeconds'] as num?)?.toInt() ?? 0,
      lengthMeters: (summary['lengthInMeters'] as num).toDouble(),
      motorwayMeters: motorway,
      hasToll: hasToll,
      maneuvers: maneuvers,
      traffic: traffic,
      speedLimits: speedLimits,
      motorwayRanges: motorwayRanges,
      cumulated: cumulated,
    );
  }
}

/// Travel time where every minute stuck in traffic counts double: Alban
/// would rather drive 10 more minutes on empty small roads than wait 10
/// minutes in a jam.
int jamAwareSeconds(RouteResult r) => r.travelTimeSeconds + r.trafficDelaySeconds;

/// Chill: what one km on a motorway / trunk / A.. / N.. road "costs" in
/// seconds. A départementale wins when it loses less than this per km of
/// big road avoided (Alban: favour départementales when the time lost is
/// negligible). 20 s/km: avoiding 10 km of nationale is worth 3 min 20.
const bigRoadSecondsPerKm = 20;

/// Chill score of [r]: live time (jams counted double) plus the big-road
/// coefficient. Lower is better.
int chillScore(RouteResult r) =>
    jamAwareSeconds(r) + ((r.majorRoadMeters ?? r.motorwayMeters) / 1000 * bigRoadSecondsPerKm).round();

/// True when [r] is a near copy of [k]: same length within 0.5% and same
/// time within 2%.
bool sameRoute(RouteResult k, RouteResult r) =>
    (k.lengthMeters - r.lengthMeters).abs() <= k.lengthMeters * 0.005 &&
    (k.travelTimeSeconds - r.travelTimeSeconds).abs() <= k.travelTimeSeconds * 0.02;

/// Drops routes that are near copies of an earlier one, to save TomTom
/// requests.
List<RouteResult> distinctRoutes(List<RouteResult> routes) {
  final kept = <RouteResult>[];
  for (final r in routes) {
    if (!kept.any((k) => sameRoute(k, r))) kept.add(r);
  }
  return kept;
}

/// Chill alternatives: those within [limitSeconds] first, best
/// [chillScore] first; slower ones after.
List<RouteResult> chillOrder(List<RouteResult> routes, int limitSeconds) {
  final inLimit = routes.where((r) => jamAwareSeconds(r) <= limitSeconds).toList()
    ..sort((a, b) => chillScore(a).compareTo(chillScore(b)));
  final slower = routes.where((r) => jamAwareSeconds(r) > limitSeconds).toList()
    ..sort((a, b) => jamAwareSeconds(a).compareTo(jamAwareSeconds(b)));
  return [...inLimit, ...slower];
}

/// Rapide is never slower than Normal, except to avoid a jam: when a Normal
/// choice is quicker than Rapide's and still ahead with jam minutes counted
/// double, Rapide takes it. [sameRules]: both modes avoid the same roads.
RoutePlan neverSlowerThan(RoutePlan fast, RoutePlan normal, {bool sameRules = true}) {
  if (!sameRules) return fast;
  final mine = fast.chosen;
  RouteResult? best;
  for (final r in normal.options) {
    if (r.liveTraffic != mine.liveTraffic || r.travelTimeSeconds >= mine.travelTimeSeconds) continue;
    if (jamAwareSeconds(r) > jamAwareSeconds(mine)) continue; // mine avoids a jam
    if (best == null || jamAwareSeconds(r) < jamAwareSeconds(best)) best = r;
  }
  return best == null ? fast : RoutePlan(best, best, [mine, ...fast.alternatives]);
}

/// Makes the modes show different routes. Normal is the reference; Rapide
/// (our engine) is there to find other optimal routes, so its alternatives
/// that Normal already shows move behind new ones, then the same for Chill.
/// Each mode keeps its own first choice: similar routes may still appear.
Map<RouteMode, RoutePlan> separateModes(Map<RouteMode, RoutePlan> plans) {
  final shown = <RouteResult>[];
  final out = <RouteMode, RoutePlan>{};
  for (final mode in const [RouteMode.normal, RouteMode.fast, RouteMode.chill]) {
    final p = plans[mode];
    if (p == null) continue;
    final alternatives = distinctRoutes([p.chosen, ...p.alternatives]).skip(1).toList();
    final fresh = alternatives.where((r) => !shown.any((s) => sameRoute(s, r))).toList();
    final seen = alternatives.where((r) => !fresh.contains(r)).toList();
    final plan = RoutePlan(p.chosen, p.fastest, [...fresh, ...seen]);
    out[mode] = plan;
    shown.addAll(plan.options);
  }
  return out;
}

/// At most [maxPoints] points of [points], evenly spaced along the line,
/// always keeping the first and last one.
List<LatLon> thinPoints(List<LatLon> points, List<double> cumulated, {required int maxPoints}) {
  if (points.length <= maxPoints) return points;
  final step = cumulated.last / (maxPoints - 1);
  final out = <LatLon>[points.first];
  var nextAt = step;
  for (var i = 1; i < points.length - 1; i++) {
    if (cumulated[i] >= nextAt) {
      out.add(points[i]);
      nextAt = cumulated[i] + step;
    }
  }
  out.add(points.last);
  return out;
}

/// Where a roundabout entered [entry] meters along the line is left. TomTom
/// does not tell, so it is read from the shape: the first bend to the right
/// after turning left around the island. Null when no such bend is near (a
/// first exit, for example, never turns left).
double? roundaboutEnd(List<LatLon> points, List<double> cumulated, double entry) {
  var left = 0.0;
  for (var i = 1; i + 1 < points.length; i++) {
    if (cumulated[i] < entry - 5) continue;
    if (cumulated[i] > entry + 250) return null;
    final turn =
        (bearingDegrees(points[i], points[i + 1]) - bearingDegrees(points[i - 1], points[i]) + 540) % 360 - 180;
    if (turn < 0) left -= turn;
    if (turn > 10 && left > 20) return cumulated[i];
  }
  return null;
}

/// What is left of [route] from [along] meters: same roads, every offset
/// shifted. Null when nothing is left.
RouteResult? remainingRoute(RouteResult route, double along) {
  final total = route.cumulated.last;
  final from = along.clamp(0.0, total).toDouble();
  final points = sliceLine(route.points, route.cumulated, from, total);
  if (points.length < 2) return null;
  final share = total == 0 ? 0.0 : (total - from) / total;
  double shift(double m) => (m - from).clamp(0.0, total).toDouble();
  final motorways = [
    for (final r in route.motorwayRanges)
      if (r.$2 > from) (shift(r.$1), shift(r.$2)),
  ];
  return RouteResult(
    label: route.label,
    points: points,
    travelTimeSeconds: (route.travelTimeSeconds * share).round(),
    trafficDelaySeconds: route.trafficDelaySeconds,
    lengthMeters: total - from,
    motorwayMeters: motorways.fold(0.0, (s, r) => s + r.$2 - r.$1),
    hasToll: route.hasToll,
    maneuvers: [
      for (final m in route.maneuvers)
        if ((m.exitMeters ?? m.offsetMeters) > from) m.moved(shift),
    ],
    traffic: [
      for (final t in route.traffic)
        if ((t.endMeters ?? t.startMeters) > from)
          TrafficSection(shift(t.startMeters), t.delaySeconds, t.kind,
              t.endMeters == null ? null : shift(t.endMeters!)),
    ],
    speedLimits: [
      for (final l in route.speedLimits)
        if (l.endMeters > from) SpeedLimitSection(shift(l.startMeters), shift(l.endMeters), l.kmh),
    ],
    motorwayRanges: motorways,
  )..majorRoadMeters = route.majorRoadMeters == null ? null : route.majorRoadMeters! * share;
}

/// True when [other] follows the same roads as [current] nearly all along.
bool sameRoads(RouteResult current, RouteResult other) {
  const step = 200.0;
  var near = 0, count = 0;
  var nextAt = 0.0;
  for (var i = 0; i < other.points.length; i++) {
    if (other.cumulated[i] < nextAt) continue;
    nextAt = other.cumulated[i] + step;
    count++;
    if (projectOnPolyline(other.points[i], current.points).distanceToLine <= 40) near++;
  }
  return count > 0 &&
      near / count >= 0.97 &&
      (current.lengthMeters - other.lengthMeters).abs() <= current.lengthMeters * 0.05 + 300;
}

/// While driving: whether [other] deserves to be offered instead of the rest
/// of the [current] route. Both must carry live times: comparing with the
/// time planned before a jam appeared would make every detour look slower.
bool worthOffering(RouteResult current, RouteResult other) {
  if (!current.liveTraffic || !other.liveTraffic || sameRoads(current, other)) return false;
  final saving = current.travelTimeSeconds - other.travelTimeSeconds;
  if (saving >= 60) return true;
  // Alban would rather drive a little longer than wait in a jam.
  return saving >= -600 &&
      current.trafficDelaySeconds - other.trafficDelaySeconds >= 180 &&
      jamAwareSeconds(current) - jamAwareSeconds(other) >= 180;
}
