import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:valhalla_router/valhalla_router.dart';

import '../geo.dart';
import '../i18n.dart';
import 'routing.dart';
import 'scenic.dart';
import 'traffic_jams.dart';

/// Costing preferences sent to the on-device engine.
///
/// `useHighways` goes from 0 (avoid motorways and trunk roads as much as
/// possible) to 1 (prefer them). Unpaved roads are always excluded. The
/// `exclude*` flags are the per-trip "sans péage / autoroute / ferry"
/// choices: hard exclusions (the route fails rather than use them).
class EngineProfile {
  final String label;
  final double useHighways;
  final double useTolls;

  /// 0 = pure time, 1 = pure distance. A little distance weight keeps routes
  /// on the direct line through town instead of long fast detours.
  final double useDistance;
  final bool shortest;
  final bool excludeTolls;
  final bool excludeHighways;
  final bool excludeFerries;
  final int alternates;

  /// Highest speed (km/h) the engine counts on, or null. With a low one, a
  /// wide straight road is worth no more than the small one next to it. Only
  /// the choice of roads changes: times are put right afterwards.
  final int? topSpeed;

  /// Dull roads, counted slower than they are so that prettier ones win: a
  /// fully dull one takes 1 + [dullPush] times its time.
  final List<DullLine> dull;
  final double dullPush;

  /// How dull a road is expected to be when nobody has judged it, 0 to 1:
  /// only roads duller than this are counted slower. With 0 the engine runs
  /// after every unknown road.
  final double usualDull;

  /// How many times slower than it is a road this dull is counted.
  double dullFactor(double dullness) => (1 + dullness * dullPush) / (1 + usualDull * dullPush);

  /// Live jams, counted slower for this request only.
  final List<SlowLine> slow;
  const EngineProfile(
    this.label, {
    required this.useHighways,
    this.useTolls = 0.5,
    this.useDistance = 0.0,
    this.shortest = false,
    this.excludeTolls = false,
    this.excludeHighways = false,
    this.excludeFerries = false,
    this.alternates = 0,
    this.topSpeed,
    this.dull = const [],
    this.dullPush = 0,
    this.usualDull = 0,
    this.slow = const [],
  });

  /// Normal: fastest legal route, any road.
  static const fastest = EngineProfile('Normal', useHighways: 1.0);

  /// The same without the motorway bias of `use_highways: 1`, which on some
  /// trips (Bordeaux-Limoges) is a quarter of an hour slower. The quicker of
  /// the two is the real fastest route.
  static const fastestNeutral = EngineProfile('Normal', useHighways: 0.5);

  /// Balanced between time and kilometres, main roads welcome but not
  /// sought. Its times are sometimes the quickest.
  static const balanced = EngineProfile('Normal', useHighways: 0.5, useDistance: 0.4);

  /// Shortest distance: only the reference for the "never more than twice
  /// the distance" rule.
  static const shortestDistance = EngineProfile('Court', useHighways: 0.5, shortest: true);

  /// Chill, calmest first: from "no big roads at all" to "a few if it saves
  /// a lot". The route with the least motorway / trunk / N-road within the
  /// detour slider is kept.
  static const chill = [
    EngineProfile('Balade', useHighways: 0.0, useTolls: 0.2, useDistance: 0.3),
    EngineProfile('Balade', useHighways: 0.0, useTolls: 0.2),
    EngineProfile('Balade', useHighways: 0.1, useTolls: 0.3),
    EngineProfile('Balade', useHighways: 0.3, useTolls: 0.4),
  ];

  EngineProfile _copy({
    double? useTolls,
    bool? excludeTolls,
    bool? excludeHighways,
    bool? excludeFerries,
    int? alternates,
    int? topSpeed,
    List<DullLine>? dull,
    double? dullPush,
    double? usualDull,
    List<SlowLine>? slow,
  }) =>
      EngineProfile(
        label,
        useHighways: useHighways,
        useTolls: useTolls ?? this.useTolls,
        useDistance: useDistance,
        shortest: shortest,
        excludeTolls: excludeTolls ?? this.excludeTolls,
        excludeHighways: excludeHighways ?? this.excludeHighways,
        excludeFerries: excludeFerries ?? this.excludeFerries,
        alternates: alternates ?? this.alternates,
        topSpeed: topSpeed ?? this.topSpeed,
        dull: dull ?? this.dull,
        dullPush: dullPush ?? this.dullPush,
        usualDull: usualDull ?? this.usualDull,
        slow: slow ?? this.slow,
      );

  /// The same profile asking the engine for [n] alternates as well.
  EngineProfile withAlternates(int n) => _copy(alternates: n);

  /// The same profile counting on [kmh] at most (see [topSpeed]).
  EngineProfile withTopSpeed(int kmh) => _copy(topSpeed: kmh);

  /// The same profile counting the [lines] slower (see [dull]).
  EngineProfile withDull(List<DullLine> lines, double push, {double usual = 0}) =>
      _copy(dull: lines, dullPush: push, usualDull: usual);

  /// The same profile counting the jammed [lines] slower (see [slow]).
  EngineProfile withSlow(List<SlowLine> lines) => _copy(slow: lines);

  /// The same profile with the per-trip exclusions added.
  EngineProfile withAvoid(RouteAvoid avoid) {
    if (!avoid.any) return this;
    return _copy(
      // useHighways is kept: motorways are excluded anyway, and it still
      // tells how much the nationales are welcome.
      useTolls: avoid.tolls ? 0.0 : null,
      excludeTolls: excludeTolls || avoid.tolls,
      excludeHighways: excludeHighways || avoid.motorways,
      excludeFerries: excludeFerries || avoid.ferries,
    );
  }
}

/// Thrown when the engine cannot route these points (outside the installed
/// region, no road nearby...). The caller falls back to TomTom.
class OfflineUnavailable implements Exception {
  final String reason;
  OfflineUnavailable(this.reason);
  @override
  String toString() => 'OfflineUnavailable: $reason';
}

/// Custom routing engine running on the phone: Valhalla on OpenStreetMap
/// tiles bundled with the app (Nouvelle-Aquitaine for now).
class OfflineRouter {
  final ValhallaRouter _engine;
  OfflineRouter([ValhallaRouter? engine]) : _engine = engine ?? ValhallaRouter();

  /// True when this build ships routing tiles.
  Future<bool> isAvailable() => _engine.open();

  /// Main route then alternates (if asked), with legal-speed travel times.
  /// Streets at [avoid] points are left out (live jams, closures).
  /// [heading] (degrees) is the car's direction: the route starts that way
  /// when the road allows it. [attributes] false skips road classes and
  /// speed limits, for trial routes where only the time matters.
  ///
  /// The engine refuses the whole request when it cannot follow one of the
  /// profile's dull roads (a closed street on it, for example): the route is
  /// then computed without them, unless [strict].
  ///
  /// [attributesWithin]: attributes are skipped too for a route longer than
  /// this many seconds, which the caller drops anyway.
  Future<List<RouteResult>> routes(LatLon from, LatLon to, EngineProfile profile,
      {List<LatLon> avoid = const [],
      double? heading,
      bool attributes = true,
      int? attributesWithin,
      bool strict = false}) async {
    if (!await _engine.open()) throw OfflineUnavailable('no tiles');
    Future<List<RouteResult>> ask() => _ask(from, to, profile,
        avoid: avoid, heading: heading, attributes: attributes, attributesWithin: attributesWithin, strict: strict);
    // Each search for pretty roads declares other dull lines: not worth
    // keeping. Jams must not be kept.
    if (profile.dull.isNotEmpty || profile.slow.isNotEmpty) return ask();
    final key = '${profile.label} $attributes $attributesWithin '
        '${jsonEncode(buildRouteRequest(from, to, profile, avoid: avoid, heading: heading))}';
    final known = _answers.remove(key) ?? ask();
    _answers[key] = known; // last used, last dropped
    if (_answers.length > _maxAnswers) _answers.remove(_answers.keys.first);
    try {
      return [for (final r in await known) r.copy()];
    } catch (_) {
      if (identical(_answers[key], known)) _answers.remove(key);
      rethrow;
    }
  }

  /// Latest answers. Both modes ask for many identical routes, one after
  /// the other since the engine handles one request at a time.
  final _answers = <String, Future<List<RouteResult>>>{};
  static const _maxAnswers = 80;

  Future<List<RouteResult>> _ask(LatLon from, LatLon to, EngineProfile profile,
      {required List<LatLon> avoid,
      required double? heading,
      required bool attributes,
      required int? attributesWithin,
      required bool strict}) async {
    final Map<String, dynamic> json;
    try {
      json = await _engine.route(buildRouteRequest(from, to, profile, avoid: avoid, heading: heading));
    } on PlatformException catch (e) {
      if (profile.dull.isNotEmpty && !strict) {
        return routes(from, to, profile.withDull(const [], 0),
            avoid: avoid, heading: heading, attributes: attributes, attributesWithin: attributesWithin);
      }
      throw OfflineUnavailable(e.message ?? e.code);
    }
    final results = <RouteResult>[];
    try {
      final trips = [
        json['trip'] as Map<String, dynamic>,
        for (final a in (json['alternates'] as List? ?? const [])) (a as Map)['trip'] as Map<String, dynamic>,
      ];
      for (final trip in trips) {
        final shape = ((trip['legs'] as List).first as Map)['shape'] as String;
        Map<String, dynamic>? edges;
        final seconds = ((trip['summary'] as Map)['time'] as num).round();
        // With a top speed, the attributes also tell the real time.
        if (profile.topSpeed != null || attributes && (attributesWithin == null || seconds <= attributesWithin)) {
          try {
            edges = await _engine.traceAttributes(buildAttributesRequest(shape));
          } catch (_) {
            edges = null; // the route is still usable without speed limits
          }
        }
        RouteResult parsed;
        try {
          parsed = parseTrip(trip, edges, profile.label, topSpeed: profile.topSpeed);
        } catch (_) {
          parsed = parseTrip(trip, null, profile.label); // odd attributes: ignore them
        }
        results.add(parsed);
      }
    } catch (e) {
      // Unexpected answer (error JSON, missing fields...).
      throw OfflineUnavailable('bad engine response: $e');
    }
    if (results.isEmpty || results.first.points.length < 2) throw OfflineUnavailable('empty route');
    return results;
  }

  /// The roads of our map under [line], drawn on another map: their exact
  /// shape and legal-speed time. Null when the engine finds none.
  Future<({List<LatLon> points, double seconds})?> roadsUnder(List<LatLon> line) async {
    try {
      final json = await _engine.traceAttributes({
        'shape': [for (final p in line) p.toJson()],
        'shape_match': 'map_snap',
        'costing': 'auto',
        'filters': {
          'attributes': ['edge.speed', 'edge.length', 'shape'],
          'action': 'include',
        },
      });
      var seconds = 0.0;
      for (final e in (json['edges'] as List).cast<Map<String, dynamic>>()) {
        seconds += (e['length'] as num) / (e['speed'] as num) * 3600;
      }
      final points = decodePolyline6(json['shape'] as String);
      return points.length < 2 || !seconds.isFinite || seconds <= 0 ? null : (points: points, seconds: seconds);
    } catch (_) {
      return null;
    }
  }

  /// Name of the road that [driven] (GPS points) follows the longest, or null.
  Future<String?> roadName(List<LatLon> driven) async {
    try {
      if (!await _engine.open()) return null;
      return longestRoadName(await _engine.traceAttributes({
        'shape': [for (final p in driven) p.toJson()],
        'shape_match': 'map_snap',
        'costing': 'auto',
        'filters': {
          'attributes': ['edge.names', 'edge.length'],
          'action': 'include',
        },
      }));
    } catch (_) {
      return null; // outside the region, or no road there
    }
  }

  /// A road number ("D 129") is preferred to the street name it goes with.
  static String? longestRoadName(Map<String, dynamic> attributes) {
    final km = <String, double>{};
    for (final e in (attributes['edges'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final names = [for (final n in e['names'] as List? ?? const []) n as String];
      if (names.isEmpty) continue;
      // The map has both "D129" and "D 129".
      final name = names
          .firstWhere(RegExp(r'^[ADMN] ?\d').hasMatch, orElse: () => names.first)
          .replaceFirstMapped(RegExp(r'^([ADMN])(\d)'), (m) => '${m[1]} ${m[2]}');
      km[name] = (km[name] ?? 0) + ((e['length'] as num?)?.toDouble() ?? 0);
    }
    if (km.isEmpty) return null;
    return km.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  static Map<String, dynamic> buildRouteRequest(LatLon from, LatLon to, EngineProfile p,
          {List<LatLon> avoid = const [], double? heading}) =>
      {
        'locations': [
          {
            ...from.toJson(),
            if (heading != null) 'heading': heading.round() % 360,
            if (heading != null) 'heading_tolerance': 60,
          },
          to.toJson(),
        ],
        if (avoid.isNotEmpty) 'exclude_locations': [for (final a in avoid) a.toJson()],
        'costing': 'auto',
        'costing_options': {
          'auto': {
            'use_highways': p.useHighways,
            'use_tolls': p.useTolls,
            'use_distance': p.useDistance,
            if (p.shortest) 'shortest': true,
            if (p.topSpeed != null) 'top_speed': p.topSpeed,
            'exclude_unpaved': true,
            'use_tracks': 0.0,
            'use_living_streets': 0.1,
            if (p.excludeTolls) 'exclude_tolls': true,
            if (p.excludeHighways) 'exclude_highways': true,
            if (p.excludeFerries) ...{'exclude_ferries': true, 'use_ferry': 0.0},
          },
        },
        if (p.dull.isNotEmpty || p.slow.isNotEmpty)
          'linear_cost_factors': [
            for (final d in p.dull)
              if (p.dullFactor(d.dullness) case final factor when factor > 1.03)
                {'shape': encodePolyline6(d.points), 'factor': factor},
            for (final s in p.slow) {'shape': encodePolyline6(s.points), 'factor': s.factor},
          ],
        if (p.alternates > 0) 'alternates': p.alternates,
        'language': L10n.tomtomLanguage,
        'units': 'kilometers',
      };

  /// Road class, speed limit and toll for every edge of a route shape.
  static Map<String, dynamic> buildAttributesRequest(String shape) => {
        'encoded_polyline': shape,
        'shape_match': 'edge_walk',
        'costing': 'auto',
        'filters': {
          'attributes': [
            'edge.road_class',
            'edge.names',
            'edge.speed_limit',
            'edge.speed',
            'edge.toll',
            'edge.begin_shape_index',
            'edge.end_shape_index',
          ],
          'action': 'include',
        },
      };

  /// Converts a Valhalla trip (single leg) to the app's [RouteResult].
  /// [topSpeed]: the one the trip was asked with, taken back out of its times.
  static RouteResult parseTrip(Map<String, dynamic> trip, Map<String, dynamic>? attributes, String label,
      {int? topSpeed}) {
    final leg = (trip['legs'] as List).first as Map<String, dynamic>;
    final summary = trip['summary'] as Map<String, dynamic>;
    final points = decodePolyline6(leg['shape'] as String);
    final cumulated = cumulativeDistances(points);
    double at(int i) => cumulated.isEmpty ? 0 : cumulated[i.clamp(0, cumulated.length - 1)];

    // Seconds counted too many before each point because of [topSpeed].
    final extra = List.filled(points.length, 0.0);
    if (topSpeed != null) {
      for (final e in (attributes?['edges'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        final speed = (e['speed'] as num?)?.toDouble() ?? 0;
        final start = (e['begin_shape_index'] as num?)?.toInt(), end = (e['end_shape_index'] as num?)?.toInt();
        if (speed <= topSpeed || start == null || end == null || end >= points.length) continue;
        extra[end] += (at(end) - at(start)) * 3.6 * (1 / topSpeed - 1 / speed);
      }
      for (var i = 1; i < extra.length; i++) {
        extra[i] += extra[i - 1];
      }
    }

    final maneuvers = <Maneuver>[];
    final raw = (leg['maneuvers'] as List).cast<Map<String, dynamic>>();
    var elapsed = 0.0;
    for (var i = 0; i < raw.length; i++) {
      final m = raw[i];
      final seconds = elapsed - extra[(m['begin_shape_index'] as num).toInt().clamp(0, extra.length - 1)];
      elapsed += (m['time'] as num?)?.toDouble() ?? 0;
      final type = (m['type'] as num).toInt();
      if (type == _roundaboutExit || type == _start || type == _startRight || type == _startLeft) continue;
      final next = i + 1 < raw.length ? raw[i + 1] : null;
      // A trip that ends inside the roundabout has no exit to count.
      final leaves = type == _roundaboutEnter && (next?['type'] as num?)?.toInt() == _roundaboutExit;
      final exit = leaves ? (m['roundabout_exit_count'] as num?)?.toInt() : null;
      maneuvers.add(Maneuver(
        at((m['begin_shape_index'] as num).toInt()),
        maneuverName(type, m, next),
        m['instruction'] as String? ?? '',
        seconds: seconds,
        roundaboutExit: exit != null && exit > 0 ? exit : null,
        exitMeters: leaves ? at((next!['begin_shape_index'] as num).toInt()) : null,
      ));
    }

    var motorway = 0.0;
    var major = 0.0;
    final majorRanges = <(double, double)>[], primaryRanges = <(double, double)>[];
    var hasToll = summary['has_toll'] == true;
    final motorwayRanges = <(double, double)>[];
    final tollRanges = <(double, double)>[];
    final speedLimits = <SpeedLimitSection>[];
    for (final e in (attributes?['edges'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final start = at((e['begin_shape_index'] as num?)?.toInt() ?? 0);
      final end = at((e['end_shape_index'] as num?)?.toInt() ?? 0);
      if (e['toll'] == true) {
        hasToll = true;
        _extend(tollRanges, start, end);
      }
      if (e['road_class'] == 'motorway') {
        motorway += end - start;
        _extend(motorwayRanges, start, end);
      }
      if (isMajorRoad(e)) {
        major += end - start;
        _extend(majorRanges, start, end);
      } else if (e['road_class'] == 'primary') {
        _extend(primaryRanges, start, end);
      }
      final limit = displayedLimit((e['speed_limit'] as num?)?.toInt());
      // 0 = unknown, 255 = unlimited in Valhalla.
      if (limit != null && limit > 0 && limit < 255) {
        final last = speedLimits.isEmpty ? null : speedLimits.last;
        if (last != null && last.kmh == limit && (last.endMeters - start).abs() < 1) {
          speedLimits[speedLimits.length - 1] = SpeedLimitSection(last.startMeters, end, limit);
        } else {
          speedLimits.add(SpeedLimitSection(start, end, limit));
        }
      }
    }

    final result = RouteResult(
      label: label,
      points: points,
      travelTimeSeconds: ((summary['time'] as num) - extra.last).round(),
      trafficDelaySeconds: 0,
      lengthMeters: (summary['length'] as num).toDouble() * 1000,
      motorwayMeters: motorway,
      hasToll: hasToll,
      maneuvers: maneuvers,
      traffic: const [],
      speedLimits: speedLimits,
      motorwayRanges: motorwayRanges,
      tollRanges: tollRanges,
    );
    return result
      ..ownEngine = true
      ..liveTraffic = false
      ..majorRoadMeters = attributes == null ? null : major
      ..majorRanges = majorRanges
      ..primaryRanges = primaryRanges;
  }

  /// Legal limit for an engine limit. The tiles count 30 km/h streets as
  /// faster ones (tool/zone30_as_40.py): 49 marks such a street, so 30 is
  /// shown. Older tiles used 40, which a real 40 cannot be told from: no
  /// limit is shown rather than a wrong one.
  static int? displayedLimit(int? kmh) => switch (kmh) {
        49 => 30,
        40 => null,
        _ => kmh,
      };

  static final _majorRef = RegExp(r'^\s*[AN]\s?\d');

  /// Motorway, trunk or any road numbered A.. / N..: what Chill avoids.
  static bool isMajorRoad(Map<String, dynamic> edge) {
    final cls = edge['road_class'];
    if (cls == 'motorway' || cls == 'trunk') return true;
    final names = edge['names'];
    if (names is List) {
      for (final n in names) {
        if (n is String && _majorRef.hasMatch(n)) return true;
      }
    }
    return false;
  }

  static void _extend(List<(double, double)> ranges, double start, double end) {
    if (ranges.isNotEmpty && (ranges.last.$2 - start).abs() < 1) {
      ranges[ranges.length - 1] = (ranges.last.$1, end);
    } else {
      ranges.add((start, end));
    }
  }

  // Valhalla maneuver types
  // (https://valhalla.github.io/valhalla/api/turn-by-turn/api-reference/#maneuver-types).
  static const _start = 1, _startRight = 2, _startLeft = 3;
  static const _roundaboutEnter = 26, _roundaboutExit = 27;

  /// Maps a Valhalla maneuver to the TomTom names the banner understands
  /// (see `maneuverIcon` in navigation.dart).
  static String maneuverName(int type, Map<String, dynamic> m, Map<String, dynamic>? next) {
    switch (type) {
      case 4:
        return 'ARRIVE';
      case 5:
        return 'ARRIVE_RIGHT';
      case 6:
        return 'ARRIVE_LEFT';
      case 9:
      case 23:
      case 37:
        return 'KEEP_RIGHT';
      case 10:
        return 'TURN_RIGHT';
      case 11:
        return 'SHARP_RIGHT';
      case 12:
      case 13:
        return 'MAKE_UTURN';
      case 14:
        return 'SHARP_LEFT';
      case 15:
        return 'TURN_LEFT';
      case 16:
      case 24:
      case 38:
        return 'KEEP_LEFT';
      case 18:
      case 20:
        return 'MOTORWAY_EXIT_RIGHT';
      case 19:
      case 21:
        return 'MOTORWAY_EXIT_LEFT';
      case _roundaboutEnter:
        return _roundaboutName(m, next);
      default:
        return 'STRAIGHT';
    }
  }

  /// Roundabout direction from the heading before entering and after the
  /// exit (traffic turns counter-clockwise in France).
  static String _roundaboutName(Map<String, dynamic> enter, Map<String, dynamic>? exit) {
    final before = (enter['bearing_before'] as num?)?.toDouble();
    final after = (exit?['bearing_after'] as num?)?.toDouble();
    if (before == null || after == null) return 'ROUNDABOUT_CROSS';
    final turn = (after - before + 360) % 360; // 0 straight, 90 right, 270 left
    if (turn < 45 || turn > 315) return 'ROUNDABOUT_CROSS';
    if (turn <= 135) return 'ROUNDABOUT_RIGHT';
    if (turn < 225) return 'ROUNDABOUT_BACK';
    return 'ROUNDABOUT_LEFT';
  }
}

/// Decodes a Google-style encoded polyline with 6 decimals (Valhalla format).
List<LatLon> decodePolyline6(String encoded) {
  final points = <LatLon>[];
  var index = 0, lat = 0, lon = 0;
  int next() {
    var result = 0, shift = 0, b = 0;
    do {
      b = encoded.codeUnitAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
  }

  while (index < encoded.length) {
    lat += next();
    lon += next();
    points.add(LatLon(lat / 1e6, lon / 1e6));
  }
  return points;
}

/// Reverse of [decodePolyline6].
String encodePolyline6(List<LatLon> points) {
  final out = StringBuffer();
  var lastLat = 0, lastLon = 0;
  void write(int v) {
    var n = v < 0 ? ~(v << 1) : v << 1;
    while (n >= 0x20) {
      out.writeCharCode((0x20 | (n & 0x1f)) + 63);
      n >>= 5;
    }
    out.writeCharCode(n + 63);
  }

  for (final p in points) {
    final lat = (p.lat * 1e6).round(), lon = (p.lon * 1e6).round();
    write(lat - lastLat);
    write(lon - lastLon);
    lastLat = lat;
    lastLon = lon;
  }
  return out.toString();
}
