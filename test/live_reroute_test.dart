import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/danger_zones.dart';
import 'package:gps_lzrs/services/mixed_route.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/signals.dart';
import 'package:gps_lzrs/services/traffic_jams.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:valhalla_router/valhalla_router.dart';


const needsKey = String.fromEnvironment('TOMTOM_KEY') == '' ? 'needs --dart-define=TOMTOM_KEY=test' : false;

/// Straight west-east route at [lat], a point every ~77 m.
RouteResult line({double lat = 46, double fromLon = 0, double toLon = 0.2, int seconds = 1200, int delay = 0}) {
  final n = ((toLon - fromLon) / 0.001).round();
  final pts = [for (var i = 0; i <= n; i++) LatLon(lat, fromLon + (toLon - fromLon) * i / n)];
  return RouteResult(
    label: 'x',
    points: pts,
    travelTimeSeconds: seconds,
    trafficDelaySeconds: delay,
    lengthMeters: cumulativeDistances(pts).last,
    motorwayMeters: 0,
    hasToll: false,
    maneuvers: [const Maneuver(3000, 'TURN_LEFT', 'a'), const Maneuver(9000, 'TURN_RIGHT', 'b')],
    traffic: const [TrafficSection(8000, 300, 'JAM', 9000)],
    speedLimits: const [SpeedLimitSection(0, 5000, 50), SpeedLimitSection(5000, 16000, 80)],
  );
}

/// Engine on a made-up map: small roads bulge north and drive at [calmKmh],
/// motorway at 120 km/h, both straight in between.
class MapEngine extends ValhallaRouter {
  final double calmKmh;
  MapEngine({this.calmKmh = 50});
  final requests = <Map<String, dynamic>>[];
  @override
  Future<bool> open() async => true;

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async {
    requests.add(request);
    final l = (request['locations'] as List).cast<Map>();
    final auto = (request['costing_options'] as Map)['auto'] as Map;
    final calm = auto['exclude_highways'] == true;
    final a = LatLon(l[0]['lat'] as double, l[0]['lon'] as double);
    final b = LatLon(l[1]['lat'] as double, l[1]['lon'] as double);
    final pts = [
      for (var i = 0; i <= 200; i++)
        LatLon(a.lat + (b.lat - a.lat) * i / 200 + (i == 0 || i == 200 ? 0 : (calm ? 0.02 : -0.02)),
            a.lon + (b.lon - a.lon) * i / 200),
    ];
    final m = cumulativeDistances(pts).last;
    return {
      'trip': {
        'summary': {'time': m / (calm ? calmKmh : 120) * 3.6, 'length': m / 1000, 'has_toll': !calm},
        'legs': [
          {
            'shape': encodePolyline6(pts),
            'maneuvers': [
              {'type': 1, 'begin_shape_index': 0, 'instruction': 'Départ'},
              {'type': 15, 'begin_shape_index': 100, 'instruction': 'Gauche'},
              {'type': 4, 'begin_shape_index': 200, 'instruction': 'Arrivée'},
            ],
          },
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> request) async {
    // Told apart by the first bend: north is small roads.
    final p = decodePolyline6(request['encoded_polyline'] as String);
    final calm = p[1].lat > p[0].lat;
    return {
      'edges': [
        {'road_class': calm ? 'secondary' : 'motorway', 'begin_shape_index': 0, 'end_shape_index': 200},
      ],
    };
  }
}

void main() {
  group('another route while driving', () {
    test('a new jam makes the detour worth offering', () {
      // Planned 20 min; a 15 min jam appears; the detour takes 25 min.
      final live = line(seconds: 2100, delay: 900);
      final detour = line(lat: 46.02, seconds: 1500);
      expect(worthOffering(live, detour), isTrue);
      expect(worthOffering(line(seconds: 1200), detour), isFalse); // no jam
    });

    test('same roads are never offered, other roads of the same length can be', () {
      expect(worthOffering(line(seconds: 1300), line(seconds: 1100)), isFalse);
      expect(worthOffering(line(seconds: 1300), line(lat: 46.01, seconds: 1100)), isTrue);
    });

    test('a little longer to avoid a long wait, not without live times', () {
      final jammed = line(seconds: 1500, delay: 600);
      expect(worthOffering(jammed, line(lat: 46.02, seconds: 1700)), isTrue);
      expect(worthOffering(jammed, line(lat: 46.02, seconds: 2150)), isFalse);
      expect(worthOffering(jammed, line(lat: 46.02, seconds: 900)..liveTraffic = false), isFalse);
    });

    test('remaining part keeps instructions, jams and limits in place', () {
      final r = remainingRoute(line(), 6000)!;
      expect(r.lengthMeters, closeTo(line().cumulated.last - 6000, 1));
      expect(r.maneuvers.single.offsetMeters, closeTo(3000, 1));
      expect(r.traffic.single.startMeters, closeTo(2000, 1));
      expect(r.speedLimitAt(10), 80);
      expect(remainingRoute(line(), 1e9), isNull);
    });

    test('refresh gives the live time of the same roads', () async {
      final client = MockClient((req) async {
        expect(req.method, 'POST');
        final pts = (jsonDecode(req.body) as Map)['supportingPoints'] as List;
        expect((pts.first as Map)['longitude'] as num, greaterThan(0.05));
        return http.Response(
            jsonEncode({
              'routes': [
                {
                  'summary': {
                    'lengthInMeters': line().cumulated.last - 6000,
                    'travelTimeInSeconds': 1800,
                    'trafficDelayInSeconds': 900,
                  },
                  'legs': [
                    {'points': pts},
                  ],
                },
              ],
            }),
            200);
      });
      final r = await RoutingService(client).refresh(line()..ownEngine = false, 6000);
      expect(r!.travelTimeSeconds, 1800);
      expect(r.trafficDelaySeconds, 900);
      expect(r.ownEngine, isFalse);
      final down = RoutingService(MockClient((_) async => http.Response('', 503)));
      expect(await down.refresh(line(), 6000), isNull);
    }, skip: needsKey);
  });

  group('danger zones across recalculations', () {
    final full = line();
    final total = full.cumulated.last;

    test('never vanish, grow or ring again in the middle of a zone', () {
      for (var k = 0; k < 200; k++) {
        final cam = [LatLon(46, 0.06 + k * 0.0001)];
        final z0 = DangerZoneService.zonesFrom(cam, full).single;
        final along = (z0.startMeters + z0.endMeters) / 2;
        final next = remainingRoute(full, along)!;
        final left = z0.endMeters - along;
        // Traffic refresh of the same road.
        expect(shiftZones([z0], total, next.cumulated.last).single.endMeters, closeTo(left, 1));
        // New route that goes on along the same road.
        final carried = carriedZone([z0], along, full, next)!;
        final all = DangerZoneService.mergeZones([carried, ...DangerZoneService.zonesFrom(cam, next)]);
        expect(all.single.startMeters, 0);
        expect(all.single.endMeters, closeTo(left, 1));
      }
    });

    test('dropped when the car takes another road', () {
      const z = DangerZone(4000, 6000);
      final a = full.points[65];
      final away = line();
      final turn = RouteResult(
          label: '',
          points: [a, LatLon(a.lat + 0.002, a.lon), LatLon(a.lat + 0.1, a.lon)],
          travelTimeSeconds: 1,
          trafficDelaySeconds: 0,
          lengthMeters: 11000,
          motorwayMeters: 0,
          hasToll: false,
          maneuvers: const [],
          traffic: const []);
      final c = carriedZone(const [z], full.cumulated[65], away, turn);
      expect(c == null || c.endMeters <= 100, isTrue);
      expect(carriedZone(const [z], 1000, full, turn), isNull);
    });
  });

  group('time limits on the engine routes', () {
    const from = LatLon(46, 0), to = LatLon(46, 1.3); // ~100 km
    // No TomTom: legal times.
    RoutingService service(MapEngine e) =>
        RoutingService(MockClient((_) async => http.Response('', 503)), null, OfflineRouter(e));

    test('Chill mixes small roads and motorway within the slider', () async {
      final e = MapEngine();
      final plan = await service(e).plan(from, to, mode: RouteMode.chill, maxDetourPercent: 50, alternatives: true);
      final fast = plan.fastest.travelTimeSeconds;
      expect(plan.fastest.motorwayShare, closeTo(1, 0.01));
      expect(plan.chosen.motorwayShare, inExclusiveRange(0.2, 0.8));
      expect(plan.chosen.travelTimeSeconds, inInclusiveRange(fast * 1.3, fast * 1.5));
      // One arrival only, offsets going forward.
      expect(plan.chosen.maneuvers.where((m) => m.maneuver == 'ARRIVE'), hasLength(1));
      // Small roads all the way stay among the choices.
      expect(plan.options.any((r) => r.motorwayMeters == 0), isTrue);
      expect(e.requests.any((r) => ((r['locations'] as List).first as Map).containsKey('heading')), isTrue);
    });

    test('the detour is a share of the trip; while driving, what is left of it', () async {
      final e = MapEngine();
      final fast = (await service(e).plan(from, to, mode: RouteMode.normal, maxDetourPercent: 0)).chosen;
      expect(chillLimitSeconds(fast, 40), closeTo(fast.travelTimeSeconds * 1.4, 1));
      // More time left than the share of the remaining way: it stays usable.
      final left = (fast.travelTimeSeconds * 1.5).round();
      final plan = await service(e)
          .plan(from, to, mode: RouteMode.chill, maxDetourPercent: 10, arriveWithinSeconds: left);
      expect(plan.chosen.travelTimeSeconds, inInclusiveRange(fast.travelTimeSeconds * 1.15, left));
    });

    test('Chill without the mix never uses a motorway', () async {
      final plan = await service(MapEngine()).plan(from, to,
          mode: RouteMode.chill, maxDetourPercent: 30, avoid: const RouteAvoid(motorways: true));
      expect(plan.chosen.motorwayMeters, 0);
      expect(plan.extraSeconds, greaterThan(30 * 60)); // compared with the real fastest
    });

    test('Chill allowance already spent: the fastest way', () async {
      final e = MapEngine();
      final fast = (await service(e).plan(from, to, mode: RouteMode.normal, maxDetourPercent: 0)).chosen;
      final plan = await service(e).plan(from, to,
          mode: RouteMode.chill, maxDetourPercent: 30, arriveWithinSeconds: fast.travelTimeSeconds);
      expect(plan.chosen.travelTimeSeconds, fast.travelTimeSeconds);
    });

    test('no toll, no motorway, no ferry: obeyed in both modes', () async {
      for (final mode in RouteMode.values) {
        final e = MapEngine();
        final plan = await service(e).plan(from, to,
            mode: mode,
            maxDetourPercent: 30,
            alternatives: true,
            avoid: const RouteAvoid(tolls: true, motorways: true, ferries: true));
        for (final r in plan.options) {
          expect(r.motorwayMeters, 0, reason: mode.name);
        }
        for (final request in e.requests) {
          final auto = (request['costing_options'] as Map)['auto'] as Map;
          expect(auto['exclude_tolls'], isTrue, reason: mode.name);
          expect(auto['exclude_ferries'], isTrue, reason: mode.name);
        }
      }
    });

    test('the car direction is sent to the engine', () async {
      final e = MapEngine();
      await service(e).plan(from, to, mode: RouteMode.normal, maxDetourPercent: 0, heading: 359.7);
      final start = (e.requests.last['locations'] as List).first as Map;
      expect(start['heading'], 0);
      expect(start['heading_tolerance'], 60);
    });

    test('a mix that turns back is refused', () {
      final a = line(toLon: 0.1), back = line(fromLon: 0.05, toLon: 0.1);
      expect(turnsBack(a, back), isTrue);
      expect(turnsBack(a, line(fromLon: 0.1, toLon: 0.2)), isFalse);
    });
  });

  test('30 km/h streets show 30, whatever speed the tiles count', () {
    expect(OfflineRouter.displayedLimit(49), 30);
    expect(OfflineRouter.displayedLimit(40), isNull);
    expect(OfflineRouter.displayedLimit(50), 50);
  });

  test('slow traffic-light server: the route does not wait for it, then uses its answer', () async {
    var calls = 0;
    final s = SignalsService(MockClient((_) async {
      calls++;
      await Future<void>.delayed(const Duration(seconds: 4));
      return http.Response('{"elements": []}', 200);
    }));
    final t = Stopwatch()..start();
    expect(await s.count([line().points]), isNull);
    expect(t.elapsedMilliseconds, lessThan(3500));
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(await s.count([line().points]), isNotNull);
    expect(calls, 1);
  });

  test('incidents: one request for both modes, and the spent quota is known', () async {
    var calls = 0;
    var status = 200;
    final jams = TrafficJamsService(MockClient((_) async {
      calls++;
      return http.Response('{"incidents": []}', status);
    }));
    final calculation = JamCalculation();
    await Future.wait([for (var i = 0; i < 3; i++) jams.around(line(lat: 46.01 + i * 0.001).points, calculation: calculation)]);
    expect(calls, 1);
    // Bordeaux-Biarritz is larger than TomTom's box limit: cut in parts.
    calls = 0;
    await jams.around([for (var i = 0; i <= 100; i++) LatLon(44.84 - i * 0.0136, -0.58 - i * 0.0098)]);
    expect(calls, 2);
    status = 403;
    await expectLater(jams.around(line(lat: 48).points), throwsA(isA<Exception>()));
    expect(jams.quotaReached, isTrue);
  }, skip: needsKey);

  test('PlatformException from the engine is a missing route, not a crash', () async {
    final service = RoutingService(MockClient((_) async => http.Response('', 503)), null, OfflineRouter(_Broken()));
    await expectLater(service.plan(const LatLon(46, 0), const LatLon(46, 0.1), mode: RouteMode.chill, maxDetourPercent: 30),
        throwsA(isA<RoutingException>()));
  });
}

class _Broken extends MapEngine {
  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async =>
      throw PlatformException(code: 'valhalla', message: 'x');
}
