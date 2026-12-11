import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../demo.dart';
import '../geo.dart';
import '../i18n.dart';
import 'offline_routing.dart';
import 'signals.dart';
import 'traffic_jams.dart';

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

  final http.Client _client;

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
    return separateModes(out);
  }

  /// Plans a route.
  ///
  /// See [RouteMode]. When the app ships routing tiles covering both points,
  /// the on-device engine chooses the roads and TomTom only adds live traffic
  /// (travel time, jams, speed limits) to the chosen routes; elsewhere, or if
  /// the engine fails, TomTom routing is used as before.
  ///
  /// In [RouteMode.chill], several variants that avoid motorways and major
  /// roads are computed, and the one with the least motorway is kept as long
  /// as it costs at most [maxDetourMinutes] more than the fastest. Travel
  /// times always use legal speeds, traffic included.
  Future<RoutePlan> plan(
    LatLon from,
    LatLon to, {
    required RouteMode mode,
    required int maxDetourMinutes,
    bool alternatives = false,
    RouteAvoid avoid = const RouteAvoid(),
  }) async {
    if (Demo.enabled) return Demo.plan(from, to, mode, alternatives: alternatives, avoid: avoid);
    _avoid = avoid;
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
    final fastest = await _route(from, to, label: 'Rapide', routeType: 'fastest');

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
    if (candidates.isEmpty) return RoutePlan(fastest, fastest);
    final chill = pickChill(_withinCap(candidates), fastest, maxDetourMinutes);
    return RoutePlan(chill, fastest, chillOrder(candidates.where((r) => !identical(r, chill) && _fits(r)).toList(),
        fastest.travelTimeSeconds + maxDetourMinutes * 60));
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
        final profile = EngineProfile.normal.withAvoid(avoid);
        final raws = await engine.routes(from, to, alternatives ? profile.withAlternates(2) : profile);
        final normal = await _bypassJams(engine, from, to, raws.first, profile);
        if (!alternatives) return RoutePlan(normal, normal);
        // Before departure only: the engine's own alternates, then TomTom's
        // eco routes to fill up to 3 choices.
        final ownAlternates = await Future.wait(raws.skip(1).map(_withTraffic));
        final tomtom = await _routes(from, to, label: 'Normal', routeType: 'eco', alternatives: 2)
            .then<List<RouteResult>>((r) => r, onError: (_) => const <RouteResult>[]);
        final own = _others(ownAlternates, normal);
        return RoutePlan(normal, normal, [...own, ..._others(tomtom, normal)]);

      case RouteMode.fast:
        final fastProfile = EngineProfile.fastest.withAvoid(avoid);
        final ownRaws = await engine.routes(from, to, alternatives ? fastProfile.withAlternates(2) : fastProfile);
        final ownRaw = ownRaws.first;
        final ownAlternates = await Future.wait(ownRaws.skip(1).map(_withTraffic));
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
        final fastestRaw = (await engine.routes(from, to, EngineProfile.fastest.withAvoid(avoid))).first;
        if (maxDetourMinutes <= 0) {
          final fastest = await _bypassJams(engine, from, to, fastestRaw, EngineProfile.fastest.withAvoid(avoid));
          if (!alternatives) return RoutePlan(fastest, fastest);
          final others = await _routes(from, to, label: 'Rapide', routeType: 'fastest', alternatives: 2)
              .then<List<RouteResult>>((r) => r, onError: (_) => const <RouteResult>[]);
          return RoutePlan(fastest, fastest, _others(others, fastest));
        }
        final profiles = [
          for (final (i, p) in EngineProfile.chill.indexed)
            i == 0 && alternatives ? p.withAvoid(avoid).withAlternates(2) : p.withAvoid(avoid),
        ];
        final variants = await Future.wait([for (final p in profiles) _tryEngineAll(engine, from, to, p)]);
        final profileOf = <RouteResult, EngineProfile>{
          for (var i = 0; i < profiles.length; i++)
            for (final r in variants[i]) r: profiles[i],
        };
        // Fastest first (reference only), then the variants from calmest to
        // least calm.
        final unique = distinctRoutes([fastestRaw, for (final v in variants) ...v]);
        final withTraffic = await Future.wait(unique.map(_withTraffic));
        final fastest = withTraffic.first;
        final limit = jamAwareSeconds(fastest) + maxDetourMinutes * 60;
        final calmIndex = calmestIndex(withTraffic, limit, _fits);
        // The fastest route is Rapide's choice; it is only offered in Chill
        // when it is itself on small roads.
        final fastestIsCalm = (fastest.majorRoadMeters ?? fastest.motorwayMeters) < 500;
        final chillRoutes = [if (fastestIsCalm) fastest, ...withTraffic.skip(1)];
        if (calmIndex < 0) {
          if (withTraffic.length < 2) return RoutePlan(fastest, fastest);
          // Nothing calm within the slider: the quickest small-road variant.
          final quickest = withTraffic.skip(1).reduce((a, b) => jamAwareSeconds(b) < jamAwareSeconds(a) ? b : a);
          return RoutePlan(quickest, fastest,
              chillOrder(chillRoutes.where((r) => !identical(r, quickest) && _fits(r)).toList(), limit));
        }
        final calm = withTraffic[calmIndex];
        final profile = profileOf[unique[calmIndex]] ?? profiles.first;
        final chosen = await _bypassJamsOn(engine, from, to, calm, profile);
        return RoutePlan(chosen, fastest,
            chillOrder(chillRoutes.where((r) => !identical(r, calm) && !identical(r, chosen) && _fits(r)).toList(), limit));
    }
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
      final raw = (await engine.routes(from, to, profile, avoid: avoid)).first;
      final r = await _withTraffic(raw);
      // Without live traffic, its legal-speed time cannot be compared fairly.
      return identical(r, raw) ? null : r;
    } catch (_) {
      return null;
    }
  }

  Future<List<RouteResult>> _tryEngineAll(OfflineRouter engine, LatLon from, LatLon to, EngineProfile p) async {
    try {
      return await engine.routes(from, to, p);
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
    final avoid = {'unpavedRoads', ...extraAvoid, ..._avoid.tomtom}.toList();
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

/// Travel time where every minute stuck in traffic counts double: Alban
/// would rather drive 10 more minutes on empty small roads than wait 10
/// minutes in a jam.
int jamAwareSeconds(RouteResult r) => r.travelTimeSeconds + r.trafficDelaySeconds;

/// Chill choice among engine routes (index 0 = fastest, never picked): the
/// one with the least motorway / trunk / A.. / N.. road (per started
/// kilometre), then the quickest, among those within [limitSeconds] (jam
/// minutes counted double) and the distance cap. -1 when none qualifies.
int calmestIndex(List<RouteResult> routes, int limitSeconds, bool Function(RouteResult) fits) {
  var best = -1;
  for (var i = 1; i < routes.length; i++) {
    final r = routes[i];
    if (jamAwareSeconds(r) > limitSeconds || !fits(r)) continue;
    if (best < 0) {
      best = i;
      continue;
    }
    final b = routes[best];
    final km = ((r.majorRoadMeters ?? r.motorwayMeters) / 1000).ceil();
    final bestKm = ((b.majorRoadMeters ?? b.motorwayMeters) / 1000).ceil();
    if (km < bestKm || (km == bestKm && jamAwareSeconds(r) < jamAwareSeconds(b))) best = i;
  }
  return best;
}

/// Chill choice: the route with the least motorway (in 5% buckets, then the
/// quickest) among those costing at most [maxDetourMinutes] more than
/// [fastest].
RouteResult pickChill(List<RouteResult> candidates, RouteResult fastest, int maxDetourMinutes) {
  final limit = fastest.travelTimeSeconds + maxDetourMinutes * 60;
  final ok = candidates.where((r) => r.travelTimeSeconds <= limit).toList()
    ..sort((a, b) {
      final sa = (a.motorwayShare * 20).round();
      final sb = (b.motorwayShare * 20).round();
      if (sa != sb) return sa.compareTo(sb);
      return a.travelTimeSeconds.compareTo(b.travelTimeSeconds);
    });
  return ok.isEmpty ? fastest : ok.first;
}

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

/// Chill alternatives: those within [limitSeconds] first, least big road
/// first (per started km), then the quickest; slower ones after.
List<RouteResult> chillOrder(List<RouteResult> routes, int limitSeconds) {
  int km(RouteResult r) => ((r.majorRoadMeters ?? r.motorwayMeters) / 1000).ceil();
  final inLimit = routes.where((r) => jamAwareSeconds(r) <= limitSeconds).toList()
    ..sort((a, b) {
      final c = km(a).compareTo(km(b));
      return c != 0 ? c : jamAwareSeconds(a).compareTo(jamAwareSeconds(b));
    });
  final slower = routes.where((r) => jamAwareSeconds(r) > limitSeconds).toList()
    ..sort((a, b) => jamAwareSeconds(a).compareTo(jamAwareSeconds(b)));
  return [...inLimit, ...slower];
}

/// Makes the modes show different routes: in Normal, then in Chill, the
/// alternatives that another mode already shows move behind the new ones.
/// Each mode keeps its own first choice.
Map<RouteMode, RoutePlan> separateModes(Map<RouteMode, RoutePlan> plans) {
  final shown = <RouteResult>[];
  final out = <RouteMode, RoutePlan>{};
  for (final mode in RouteMode.values) {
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
