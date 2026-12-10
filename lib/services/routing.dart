import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../geo.dart';
import '../i18n.dart';
import 'signals.dart';

/// A guidance instruction (for the arrow + distance banner).
class Maneuver {
  final double offsetMeters;
  final String maneuver; // e.g. TURN_LEFT, ROUNDABOUT_RIGHT, KEEP_LEFT
  final String message;
  const Maneuver(this.offsetMeters, this.maneuver, this.message);
}

/// A slowed-down stretch (jam, accident, road works) along the route.
class TrafficSection {
  final double startMeters;
  final int delaySeconds;
  final String kind; // JAM, ROAD_WORK, ACCIDENT, ROAD_CLOSURE
  const TrafficSection(this.startMeters, this.delaySeconds, this.kind);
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
  const RoutePlan(this.chosen, this.fastest);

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

  final http.Client _client;
  final SignalsService? _signals;
  RoutingService([http.Client? client, SignalsService? signals])
      : _client = client ?? http.Client(),
        _signals = signals;

  /// Plans a route.
  ///
  /// See [RouteMode]. In [RouteMode.chill], several variants that avoid
  /// motorways and major roads are computed, and the one with the least
  /// motorway is kept as long as it costs at most [maxDetourMinutes] more than
  /// the fastest. Travel times always use legal speeds, traffic included.
  Future<RoutePlan> plan(
    LatLon from,
    LatLon to, {
    required RouteMode mode,
    required int maxDetourMinutes,
  }) async {
    if (mode == RouteMode.normal) {
      final normal = await _route(from, to, label: 'Normal', routeType: 'eco');
      return RoutePlan(normal, normal);
    }
    if (mode == RouteMode.fast) {
      final best = await _fastest(from, to);
      return RoutePlan(best, best);
    }
    final fastest = await _route(from, to, label: 'Rapide', routeType: 'fastest');
    if (maxDetourMinutes <= 0) return RoutePlan(fastest, fastest);

    final candidates = <RouteResult>[fastest];
    final variants = await Future.wait([
      _tryRoute(from, to, label: 'Chill', routeType: 'thrilling'),
      _tryRoute(from, to,
          label: 'Chill', routeType: 'fastest', extraAvoid: ['motorways']),
      _tryRoute(from, to,
          label: 'Chill', routeType: 'thrilling', extraAvoid: ['motorways']),
    ]);
    candidates.addAll(variants.whereType<RouteResult>());

    final limit = fastest.travelTimeSeconds + maxDetourMinutes * 60;
    final ok = candidates.where((r) => r.travelTimeSeconds <= limit).toList()
      ..sort((a, b) {
        // Least motorway first (in 5% buckets), then shortest travel time.
        final sa = (a.motorwayShare * 20).round();
        final sb = (b.motorwayShare * 20).round();
        if (sa != sb) return sa.compareTo(sb);
        return a.travelTimeSeconds.compareTo(b.travelTimeSeconds);
      });
    return RoutePlan(ok.first, fastest);
  }

  /// Rapide mode: compares TomTom alternatives on live travel time plus a
  /// small penalty per traffic light and stop sign, so a route that is
  /// 1 min shorter on paper but crosses many lights loses to a smoother one.
  Future<RouteResult> _fastest(LatLon from, LatLon to) async {
    final routes = await _routes(from, to, label: 'Rapide', routeType: 'fastest', alternatives: 3);
    final signals = _signals;
    if (signals == null) return routes.first;
    final counts = await signals.count([for (final r in routes) r.points]);
    if (counts == null) return routes.first;
    for (var i = 0; i < routes.length; i++) {
      routes[i].controls = counts[i];
    }
    int score(RouteResult r) => r.travelTimeSeconds + (r.controls?.penaltySeconds ?? 0);
    return (routes..sort((a, b) => score(a).compareTo(score(b)))).first;
  }

  Future<RouteResult?> _tryRoute(LatLon from, LatLon to,
      {required String label, required String routeType, List<String> extraAvoid = const []}) async {
    try {
      return await _route(from, to, label: label, routeType: routeType, extraAvoid: extraAvoid);
    } catch (_) {
      return null; // e.g. route > 900 km in thrilling mode
    }
  }

  Future<RouteResult> _route(LatLon from, LatLon to,
          {required String label, required String routeType, List<String> extraAvoid = const []}) async =>
      (await _routes(from, to, label: label, routeType: routeType, extraAvoid: extraAvoid)).first;

  /// Main route and alternatives, sorted by travel time (traffic included).
  Future<List<RouteResult>> _routes(LatLon from, LatLon to,
      {required String label,
      required String routeType,
      List<String> extraAvoid = const [],
      int alternatives = 0}) async {
    if (Config.tomtomKey.isEmpty) {
      throw RoutingException(tr('Clé TomTom manquante dans ce build.', 'TomTom key missing in this build.'));
    }
    final locations = '${from.lat},${from.lon}:${to.lat},${to.lon}';
    final avoid = ['unpavedRoads', ...extraAvoid];
    final common = <String, List<String>>{
      'key': [Config.tomtomKey],
      'routeType': [routeType],
      'travelMode': ['car'],
      'avoid': avoid,
      'sectionType': ['motorway', 'traffic', 'toll', 'speedLimit'],
      if (alternatives > 0) 'maxAlternatives': ['$alternatives'],
    };

    // 1) Classic Routing API: also returns guidance instructions.
    final classic = Uri.https('api.tomtom.com', '/routing/1/calculateRoute/$locations/json', {
      ...common,
      'traffic': ['true'],
      'instructionsType': ['text'],
      'language': [L10n.tomtomLanguage],
    });
    var res = await _client.get(classic).timeout(requestTimeout);

    // 2) Fall back to the Orbis API if the key only has access to it.
    if (res.statusCode == 403 || res.statusCode == 404) {
      final orbis = Uri.https('api.tomtom.com', '/maps/orbis/routing/calculateRoute/$locations/json', {
        ...common,
        'apiVersion': ['2'],
        'traffic': ['live'],
      });
      res = await _client.get(orbis).timeout(requestTimeout);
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
      maneuvers.add(Maneuver(
        (m['routeOffsetInMeters'] as num?)?.toDouble() ?? 0,
        (m['maneuver'] as String? ?? '').toUpperCase(),
        m['message'] as String? ?? '',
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
