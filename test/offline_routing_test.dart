import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/traffic_jams.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:valhalla_router/valhalla_router.dart';

// Fixtures: real Valhalla 3.6.3 answers on the Andorra test tiles of
// valhalla-mobile (data © OpenStreetMap contributors, ODbL).
Map<String, dynamic> fixture(String name) =>
    jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map<String, dynamic>;

/// Engine stub: answers each `route` request with a canned trip chosen from
/// the requested `use_highways` value.
class FakeEngine extends ValhallaRouter {
  final bool hasTiles;
  final Map<double, Map<String, dynamic>> tripsByHighways;
  final Map<String, dynamic>? tripAvoidingJams;
  final List<Map<String, dynamic>> requests = [];
  FakeEngine(this.tripsByHighways, {this.hasTiles = true, this.tripAvoidingJams});

  @override
  Future<bool> open() async => hasTiles;

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async {
    requests.add(request);
    final h = ((request['costing_options'] as Map)['auto'] as Map)['use_highways'] as double;
    final trip = request.containsKey('exclude_locations') ? tripAvoidingJams : tripsByHighways[h];
    if (trip == null) {
      throw PlatformException(code: 'valhalla', message: 'No suitable edges near location');
    }
    return {'trip': trip};
  }

  @override
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> request) async =>
      throw PlatformException(code: 'valhalla');
}

/// Engine stub answering an error document instead of a trip.
class OddEngine extends ValhallaRouter {
  @override
  Future<bool> open() async => true;

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async =>
      {'error_code': 442, 'error': 'No path could be found for input'};
}

/// Minimal Valhalla trip from (46, 0) to (46, 0.1), straight or through
/// [via].
Map<String, dynamic> trip({required double seconds, required double km, LatLon via = const LatLon(46.0, 0.05)}) {
  final points = [const LatLon(46.0, 0.0), via, const LatLon(46.0, 0.1)];
  return {
    'summary': {'time': seconds, 'length': km, 'has_toll': false},
    'legs': [
      {
        'shape': encodePolyline6(points),
        'maneuvers': [
          {'type': 1, 'begin_shape_index': 0, 'instruction': 'Départ'},
          {'type': 15, 'begin_shape_index': 1, 'instruction': 'Tournez à gauche.'},
          {'type': 4, 'begin_shape_index': 2, 'instruction': 'Arrivée.'},
        ],
      },
    ],
  };
}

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

String tomtomRoute(int seconds, double lat, {int delay = 0}) => jsonEncode({
      'routes': [
        {
          'summary': {'lengthInMeters': 7900, 'travelTimeInSeconds': seconds, 'trafficDelayInSeconds': delay},
          'legs': [
            {
              'points': [
                {'latitude': 46.0, 'longitude': 0.0},
                {'latitude': lat, 'longitude': 0.05},
                {'latitude': 46.0, 'longitude': 0.1},
              ],
            },
          ],
        },
      ],
    });

/// TomTom stub: a 600 s jam on the straight road at latitude 46; route
/// reconstruction answers [detourSeconds] for routes passing north of it
/// (latitude > 46.001) and [mainSeconds] otherwise.
MockClient jamClient({required int mainSeconds, required int mainDelay, required int detourSeconds}) =>
    MockClient((req) async {
      if (req.url.path.contains('incidentDetails')) {
        return http.Response(
            jsonEncode({
              'incidents': [
                {
                  'geometry': {
                    'type': 'LineString',
                    'coordinates': [
                      for (var i = 0; i <= 10; i++) [0.03 + i * 0.004, 46.0],
                    ],
                  },
                  'properties': {'iconCategory': 6, 'magnitudeOfDelay': 3, 'delay': 600},
                },
              ],
            }),
            200);
      }
      if (req.method == 'POST') {
        final viaLat = ((jsonDecode(req.body) as Map)['supportingPoints'] as List)[1]['latitude'] as num;
        return viaLat > 46.001
            ? http.Response(tomtomRoute(detourSeconds, 46.003), 200)
            : http.Response(tomtomRoute(mainSeconds, 46.0, delay: mainDelay), 200);
      }
      return http.Response(tomtomRoute(mainSeconds + 100, 46.0, delay: mainDelay), 200); // TomTom alternatives
    });

void main() {
  test('polyline6 round trip', () {
    const pts = [LatLon(46.3237, -0.4588), LatLon(45.7464, -0.6333)];
    final decoded = decodePolyline6(encodePolyline6(pts));
    expect(decoded.length, 2);
    expect(decoded[1].lat, closeTo(45.7464, 1e-6));
    expect(decoded[1].lon, closeTo(-0.6333, 1e-6));
  });

  test('parses a real Valhalla trip with edge attributes', () {
    final route = fixture('valhalla_route');
    final r = OfflineRouter.parseTrip(
        route['trip'] as Map<String, dynamic>, fixture('valhalla_attributes'), 'Normal');

    expect(r.lengthMeters, closeTo(8958, 1));
    expect(r.travelTimeSeconds, 547);
    // The decoded shape has the same length as Valhalla's summary.
    expect(r.cumulated.last, closeTo(r.lengthMeters, r.lengthMeters * 0.02));
    expect(r.motorwayMeters, 0); // trunk and primary roads only
    expect(r.speedLimits, isNotEmpty);
    expect(r.speedLimitAt(10), 50);

    final names = r.maneuvers.map((m) => m.maneuver).toList();
    expect(names.first, 'KEEP_RIGHT'); // start and roundabout exits are skipped
    expect(names, contains('ROUNDABOUT_CROSS'));
    expect(names, contains('MOTORWAY_EXIT_RIGHT'));
    expect(names.last, 'ARRIVE_RIGHT');
    expect(r.maneuvers.first.message, startsWith('Serrez à droite'));
    // Offsets go forward along the route.
    for (var i = 1; i < r.maneuvers.length; i++) {
      expect(r.maneuvers[i].offsetMeters, greaterThanOrEqualTo(r.maneuvers[i - 1].offsetMeters));
    }
  });

  test('motorway ranges and speed limits from edges', () {
    final t = trip(seconds: 600, km: 7.7);
    final attributes = {
      'edges': [
        {'road_class': 'motorway', 'speed_limit': 130, 'toll': true, 'begin_shape_index': 0, 'end_shape_index': 1},
        {'road_class': 'secondary', 'speed_limit': 80, 'toll': false, 'begin_shape_index': 1, 'end_shape_index': 2},
      ],
    };
    final r = OfflineRouter.parseTrip(t, attributes, 'Chill');
    expect(r.hasToll, isTrue);
    expect(r.motorwayShare, closeTo(0.5, 0.01));
    expect(r.isMotorwayAt(1000), isTrue);
    expect(r.isMotorwayAt(6000), isFalse);
    expect(r.speedLimitAt(1000), 130);
    expect(r.speedLimitAt(6000), 80);
  });

  test('roundabout direction from bearings', () {
    String name(num before, num after) =>
        OfflineRouter.maneuverName(26, {'bearing_before': before}, {'bearing_after': after});
    expect(name(0, 5), 'ROUNDABOUT_CROSS');
    expect(name(0, 90), 'ROUNDABOUT_RIGHT');
    expect(name(350, 260), 'ROUNDABOUT_LEFT');
    expect(name(90, 270), 'ROUNDABOUT_BACK');
  });

  test('route request carries the profile and excludes unpaved roads', () {
    final req = OfflineRouter.buildRouteRequest(
        const LatLon(46.3, -0.46), const LatLon(45.7, -0.63), EngineProfile.chill.first);
    final auto = (req['costing_options'] as Map)['auto'] as Map;
    expect(req['costing'], 'auto');
    expect(auto['use_highways'], 0.0);
    expect(auto['exclude_unpaved'], isTrue);
    expect(req['language'], 'fr-FR');
  });

  group('RoutingService with the on-device engine', () {
    const from = LatLon(46.0, 0.0), to = LatLon(46.0, 0.1);

    test('Chill keeps the calmest engine route within the detour (TomTom down: legal times)', () async {
      // use_highways 1.0 = fastest, 0.0 = calmest but +20 min, 0.1 = +8 min.
      final engine = FakeEngine({
        1.0: trip(seconds: 3000, km: 60),
        0.0: trip(seconds: 4200, km: 55),
        0.1: trip(seconds: 3480, km: 57),
        0.3: trip(seconds: 3000, km: 60), // duplicate of the fastest
      });
      final client = MockClient((_) async => http.Response('TomTom unavailable', 503));
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.chill, maxDetourMinutes: 10);
      expect(plan.fastest.travelTimeSeconds, 3000);
      expect(plan.chosen.travelTimeSeconds, 3480);
      expect(plan.chosen.ownEngine, isTrue);
      // Shortest-distance reference + fastest + 4 Chill variants.
      expect(engine.requests.length, 6);
    });

    test('never more than twice the shortest distance', () async {
      final engine = FakeEngine({
        0.5: trip(seconds: 2400, km: 25), // shortest road distance
        1.0: trip(seconds: 3000, km: 60),
        0.0: trip(seconds: 3200, km: 57), // calmest but 57 km > 2 x 25
        0.1: trip(seconds: 3500, km: 45),
      });
      final client = MockClient((_) async => http.Response('TomTom unavailable', 503));
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.chill, maxDetourMinutes: 10);
      expect(plan.chosen.lengthMeters, 45000);
      expect(plan.alternatives.any((r) => r.lengthMeters > 50000), isFalse);
    });

    test('falls back to TomTom outside the installed region', () async {
      final engine = FakeEngine({}); // every request fails: no edges near location
      var tomtomCalls = 0;
      final client = MockClient((req) async {
        tomtomCalls++;
        return http.Response(
            jsonEncode({
              'routes': [
                {
                  'summary': {'lengthInMeters': 7700, 'travelTimeInSeconds': 500},
                  'legs': [
                    {
                      'points': [
                        {'latitude': 46.0, 'longitude': 0.0},
                        {'latitude': 46.0, 'longitude': 0.1},
                      ],
                    },
                  ],
                },
              ],
            }),
            200);
      });
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.normal, maxDetourMinutes: 10);
      expect(plan.chosen.ownEngine, isFalse);
      expect(plan.chosen.travelTimeSeconds, 500);
      expect(tomtomCalls, 1);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('an unexpected engine answer falls back to TomTom', () async {
      final engine = OddEngine();
      final client = MockClient((_) async => http.Response(tomtomRoute(500, 46.0), 200));
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.normal, maxDetourMinutes: 10);
      expect(plan.chosen.ownEngine, isFalse);
      expect(plan.chosen.travelTimeSeconds, 500);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('Rapide never lets a no-traffic engine time beat live TomTom times', () async {
      final engine = FakeEngine({1.0: trip(seconds: 600, km: 18)}); // rocade, empty-road time
      final client = MockClient((req) async {
        if (req.method == 'POST') return http.Response('forbidden', 403); // reconstruction refused
        return http.Response(tomtomRoute(2100, 46.0, delay: 900), 200); // live: 35 min
      });
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.fast, maxDetourMinutes: 10);
      expect(plan.chosen.travelTimeSeconds, 2100);
      expect(plan.chosen.liveTraffic, isTrue);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('online, an engine route without live traffic gives way to TomTom', () async {
      final engine = FakeEngine({0.5: trip(seconds: 600, km: 18)});
      final client = MockClient((req) async {
        if (req.method == 'POST') return http.Response('error', 500); // reconstruction fails
        return http.Response(tomtomRoute(2100, 46.0, delay: 900), 200);
      });
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.normal, maxDetourMinutes: 10);
      expect(plan.chosen.ownEngine, isFalse);
      expect(plan.chosen.travelTimeSeconds, 2100);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('reconstruction falls back to the Orbis API', () async {
      final engine = FakeEngine({0.5: trip(seconds: 600, km: 7.9)});
      final paths = <String>[];
      final client = MockClient((req) async {
        paths.add(req.url.path);
        if (req.url.path.startsWith('/routing/1/')) return http.Response('forbidden', 403);
        return http.Response(tomtomRoute(900, 46.0, delay: 120), 200);
      });
      final service = RoutingService(client, null, OfflineRouter(engine));
      final plan = await service.plan(from, to, mode: RouteMode.normal, maxDetourMinutes: 10);
      expect(plan.chosen.travelTimeSeconds, 900);
      expect(plan.chosen.liveTraffic, isTrue);
      expect(plan.chosen.ownEngine, isTrue);
      expect(paths.any((p) => p.contains('/maps/orbis/')), isTrue);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('no tiles in this build: TomTom only', () async {
      final engine = FakeEngine({1.0: trip(seconds: 1, km: 1)}, hasTiles: false);
      final service = RoutingService(
          MockClient((_) async => http.Response('{"routes": []}', 200)), null, OfflineRouter(engine));
      await expectLater(
          service.plan(from, to, mode: RouteMode.normal, maxDetourMinutes: 0), throwsA(isA<RoutingException>()));
      expect(engine.requests, isEmpty);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);
  });

  group('jams', () {
    const route = [LatLon(46.0, 0.0), LatLon(46.0, 0.05), LatLon(46.0, 0.1)];

    test('parses TomTom incidents and keeps real jams and closures', () {
      Map<String, dynamic> incident(int cat, int mag, int delay) => {
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [0.04, 46.0],
                [0.045, 46.0],
              ],
            },
            'properties': {'iconCategory': cat, 'magnitudeOfDelay': mag, 'delay': delay},
          };
      final jams = TrafficJamsService.parse({
        'incidents': [incident(6, 3, 600), incident(6, 1, 20), incident(8, 4, 0)],
      });
      expect(jams.length, 2);
      expect(jams.last.closed, isTrue);
    });

    test('exclusion points sit on the route, away from its ends', () {
      final jam = Jam([for (var i = 0; i <= 20; i++) LatLon(46.0, 0.03 + i * 0.002)], 600);
      final offRoute = Jam(const [LatLon(46.01, 0.05), LatLon(46.01, 0.06)], 900);
      final atStart = Jam(const [LatLon(46.0, 0.0), LatLon(46.0, 0.001)], 900);
      final points = jamExclusions([offRoute, jam, atStart], route);
      expect(points, isNotEmpty);
      expect(points.length, inInclusiveRange(10, 21)); // about one every 150 m over 3 km
      for (final p in points) {
        expect(p.lat, 46.0);
        expect(p.lon, inInclusiveRange(0.03, 0.07));
      }
    });

    test('Normal drives 5 more minutes on empty streets rather than wait 10 in a jam', () async {
      final engine = FakeEngine(
        {0.5: trip(seconds: 600, km: 7.7)},
        tripAvoidingJams: trip(seconds: 700, km: 8, via: const LatLon(46.003, 0.05)),
      );
      final client = jamClient(mainSeconds: 1200, mainDelay: 600, detourSeconds: 1500);
      final service = RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client));
      final plan = await service.plan(const LatLon(46.0, 0.0), const LatLon(46.0, 0.1),
          mode: RouteMode.normal, maxDetourMinutes: 10);
      expect(plan.chosen.travelTimeSeconds, 1500);
      expect(jamAwareSeconds(plan.chosen), lessThan(1800));
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('Chill also bypasses a jam on its calm route', () async {
      final engine = FakeEngine(
        {1.0: trip(seconds: 500, km: 7.7), 0.0: trip(seconds: 600, km: 7.8, via: const LatLon(45.999, 0.05))},
        tripAvoidingJams: trip(seconds: 700, km: 8, via: const LatLon(46.003, 0.05)),
      );
      final client = jamClient(mainSeconds: 1200, mainDelay: 600, detourSeconds: 1000);
      final service = RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client));
      final plan = await service.plan(const LatLon(46.0, 0.0), const LatLon(46.0, 0.1),
          mode: RouteMode.chill, maxDetourMinutes: 10);
      expect(plan.chosen.travelTimeSeconds, 1000);
      final avoided = engine.requests.firstWhere((r) => r.containsKey('exclude_locations'));
      expect(((avoided['costing_options'] as Map)['auto'] as Map)['use_highways'], 0.0);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);

    test('Rapide takes the small streets around a jam when TomTom says they are faster', () async {
      final engine = FakeEngine(
        {1.0: trip(seconds: 600, km: 7.7)},
        tripAvoidingJams: trip(seconds: 700, km: 8, via: const LatLon(46.003, 0.05)),
      );
      final client = jamClient(mainSeconds: 1200, mainDelay: 600, detourSeconds: 720);
      final service = RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client));
      final plan = await service.plan(const LatLon(46.0, 0.0), const LatLon(46.0, 0.1),
          mode: RouteMode.fast, maxDetourMinutes: 10);
      expect(plan.chosen.travelTimeSeconds, 720);
      expect(plan.chosen.ownEngine, isTrue);
      final avoided = engine.requests.firstWhere((r) => r.containsKey('exclude_locations'));
      expect((avoided['exclude_locations'] as List), isNotEmpty);
    }, skip: const String.fromEnvironment('TOMTOM_KEY').isEmpty ? 'needs --dart-define=TOMTOM_KEY=test' : false);
  });

  test('Chill prefers the route with the fewest km on big roads', () {
    RouteResult r(int s, double major) => RouteResult(
        label: 'x',
        points: const [LatLon(46, 0), LatLon(46, 0.1)],
        travelTimeSeconds: s,
        trafficDelaySeconds: 0,
        lengthMeters: 30000,
        motorwayMeters: 0,
        hasToll: false,
        maneuvers: const [],
        traffic: const [])
      ..majorRoadMeters = major;
    final routes = [r(1800, 20000), r(2000, 8000), r(2300, 1500), r(2500, 0), r(2100, 1200)];
    // Limit 40 min: 2500 s is too slow. 2100 s with 1.2 km of big road
    // (score 2124) beats 2000 s with 8 km (2160) and 2300 s with 1.5 km.
    expect(calmestIndex(routes, 2400, (_) => true), 4);
    // 2500 s with no big road at all is 6 min 40 slower to avoid 1.2 km:
    // not negligible, still 2100 s.
    expect(calmestIndex(routes, 2600, (_) => true), 4);
    expect(calmestIndex(routes, 1900, (_) => true), -1);
    // Avoiding 10 km of nationale for 2 more minutes: the départementale.
    final n = [r(1800, 20000), r(1900, 10000), r(2020, 0)];
    expect(calmestIndex(n, 2400, (_) => true), 2);
  });

  test('big roads: motorway, trunk, A.. and N.. numbers', () {
    expect(OfflineRouter.isMajorRoad({'road_class': 'trunk'}), isTrue);
    expect(OfflineRouter.isMajorRoad({'road_class': 'primary', 'names': ['N 10']}), isTrue);
    expect(OfflineRouter.isMajorRoad({'road_class': 'primary', 'names': ['A10', 'L'"'"'Aquitaine']}), isTrue);
    expect(OfflineRouter.isMajorRoad({'road_class': 'secondary', 'names': ['D 137', 'Avenue Neuve']}), isFalse);
  });

  test('per-trip ticks become hard exclusions', () {
    final p = EngineProfile.normal.withAvoid(const RouteAvoid(tolls: true, ferries: true));
    final auto = (OfflineRouter.buildRouteRequest(const LatLon(46, 0), const LatLon(46, 0.1), p)['costing_options']
        as Map)['auto'] as Map;
    expect(auto['exclude_tolls'], isTrue);
    expect(auto['exclude_ferries'], isTrue);
    expect(auto.containsKey('exclude_highways'), isFalse);
    expect(identical(EngineProfile.normal.withAvoid(const RouteAvoid()), EngineProfile.normal), isTrue);
  });

  test('thinPoints keeps ends and caps the count', () {
    final pts = [for (var i = 0; i <= 5000; i++) LatLon(46.0, i * 0.0001)];
    final thin = thinPoints(pts, cumulativeDistances(pts), maxPoints: 100);
    expect(thin.length, lessThanOrEqualTo(100));
    expect(thin.first, pts.first);
    expect(thin.last, pts.last);
  });

  test('distinctRoutes drops near copies', () {
    RouteResult r(int s, double m) => RouteResult(
        label: 'x',
        points: const [LatLon(46, 0), LatLon(46, 0.1)],
        travelTimeSeconds: s,
        trafficDelaySeconds: 0,
        lengthMeters: m,
        motorwayMeters: 0,
        hasToll: false,
        maneuvers: const [],
        traffic: const []);
    expect(distinctRoutes([r(1000, 10000), r(1005, 10010), r(1300, 12000)]).length, 2);
  });
}
