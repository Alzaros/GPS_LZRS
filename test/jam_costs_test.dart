import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/jam_costs.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/traffic_jams.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:valhalla_router/valhalla_router.dart';

const from = LatLon(46.0, 0.0), to = LatLon(46.0, 0.1);

/// Places every jam where it is drawn, at 36 km/h, and refuses requests with
/// a slow road at [refusedLat]. The route goes north once a jam is counted.
class JamEngine extends ValhallaRouter {
  final bool places;
  final double? refusedLat;
  final requests = <Map<String, dynamic>>[];
  var placings = 0;
  JamEngine({this.places = true, this.refusedLat});

  @override
  Future<bool> open() async => true;

  List<Map> _lines(Map<String, dynamic> r) => (r['linear_cost_factors'] as List? ?? const []).cast<Map>();

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> r) async {
    requests.add(r);
    final lines = _lines(r);
    if (lines.any((l) => decodePolyline6(l['shape'] as String).first.lat == refusedLat)) {
      throw PlatformException(code: 'valhalla', message: 'Failed to edge walk line feature');
    }
    final via = lines.isNotEmpty || r.containsKey('exclude_locations') ? 46.003 : 46.0;
    return {
      'trip': {
        'summary': {'time': via == 46.0 ? 600 : 700, 'length': 7.8, 'has_toll': false},
        'legs': [
          {
            'shape': encodePolyline6([from, LatLon(via, 0.05), to]),
            'maneuvers': [
              {'type': 1, 'begin_shape_index': 0},
              {'type': 4, 'begin_shape_index': 2},
            ],
          },
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> r) async {
    if (!places || r['shape_match'] != 'map_snap') throw PlatformException(code: 'valhalla');
    placings++;
    final line = [for (final p in r['shape'] as List) LatLon(p['lat'] as double, p['lon'] as double)];
    return {
      'shape': encodePolyline6(line),
      'edges': [
        {'length': cumulativeDistances(line).last / 1000, 'speed': 36},
      ],
    };
  }
}

Jam jam(double lat, int delay, {bool closed = false}) =>
    Jam([for (var i = 0; i <= 10; i++) LatLon(lat, 0.03 + i * 0.004)], delay, closed: closed);

MockClient tomtom() => MockClient((req) async {
      if (req.url.path.contains('incidentDetails')) {
        return http.Response(
            jsonEncode({
              'incidents': [
                for (final lat in [46.0, 46.01])
                  {
                    'geometry': {
                      'type': 'LineString',
                      'coordinates': [for (final p in jam(lat, 600).line) [p.lon, p.lat]],
                    },
                    'properties': {'iconCategory': 6, 'magnitudeOfDelay': 3, 'delay': 600},
                  },
              ],
            }),
            200);
      }
      if (req.method != 'POST') return http.Response('', 500);
      final lat = ((jsonDecode(req.body) as Map)['supportingPoints'] as List)[1]['latitude'] as num;
      final jammed = lat < 46.001;
      return http.Response(
          jsonEncode({
            'routes': [
              {
                'summary': {
                  'lengthInMeters': 7800,
                  'travelTimeInSeconds': jammed ? 1200 : 720,
                  'trafficDelayInSeconds': jammed ? 600 : 0,
                },
                'legs': [
                  {
                    'points': [
                      for (final p in [from, LatLon(lat.toDouble(), 0.05), to]) {'latitude': p.lat, 'longitude': p.lon},
                    ],
                  },
                ],
              },
            ],
          }),
          200);
    });

void main() {
  const needsKey = String.fromEnvironment('TOMTOM_KEY') == '' ? 'needs --dart-define=TOMTOM_KEY=test' : false;

  test('a jam costs twice its delay on its own roads, a closed road an hour', () async {
    final costs = await JamCosts(OfflineRouter(JamEngine()), JamCalculation())
        .of([jam(46.0, 600), jam(46.01, 0, closed: true)], const [from, to]);
    double added(SlowLine l) => cumulativeDistances(l.points).last / 10 * (l.factor - 1); // 36 km/h
    expect(costs, hasLength(2));
    // The ends are cut in the middle of their segments: 9 of 10 parts left.
    expect(added(costs![0]), closeTo(1200, 5));
    expect(added(costs[1]), closeTo(3600, 15));
  });

  test('a jam of the route that cannot be placed is not ignored', () async {
    final costs = JamCosts(OfflineRouter(JamEngine(places: false)), JamCalculation());
    expect(await costs.of([jam(46.0, 600)], const [from, to]), isNull);
    expect(await costs.of([jam(46.05, 600)], const [from, to]), isEmpty);
  });

  test('many closed roads far away do not hide a jam next to the route', () async {
    final far = [for (var i = 0; i < JamCosts.maxJams + 20; i++) jam(47 + i / 100, 0, closed: true)];
    final calculation = JamCalculation();
    final near = jam(46.01, 300);
    await JamCosts(OfflineRouter(JamEngine()), calculation).of([...far, near, jam(46.0, 600)], const [from, to]);
    expect(calculation.placed, contains(near));
    expect(calculation.placed, hasLength(JamCosts.maxJams));
  });

  test('the ends of a line stay clear of crossings', () {
    const line = [LatLon(46, 0), LatLon(46, 0.00005), LatLon(46, 0.001), LatLon(46, 0.002), LatLon(46, 0.00204)];
    final inside = insideCrossings(line);
    expect(inside.first.lon, closeTo(0.000525, 1e-6));
    expect(inside.last.lon, closeTo(0.0015, 1e-6));
    expect(inside, hasLength(3));
  });

  test('Normal is computed with every jam of the area', () async {
    final engine = JamEngine();
    final client = tomtom();
    final plan = await RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client))
        .plan(from, to, mode: RouteMode.normal, maxDetourPercent: 10);
    expect(plan.chosen.travelTimeSeconds, 720);
    final asked = engine.requests.singleWhere((r) => r.containsKey('linear_cost_factors'));
    expect(asked['linear_cost_factors'], hasLength(2));
    expect(engine.requests.where((r) => r.containsKey('exclude_locations')), isEmpty);
  }, skip: needsKey);

  test('a jam the engine refuses is dropped, the others still count', () async {
    final engine = JamEngine(refusedLat: 46.01);
    final client = tomtom();
    final plan = await RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client))
        .plan(from, to, mode: RouteMode.normal, maxDetourPercent: 10);
    expect(plan.chosen.travelTimeSeconds, 720);
    expect(engine.requests.last['linear_cost_factors'], hasLength(1));
    expect(engine.requests.where((r) => r.containsKey('exclude_locations')), isEmpty);
  }, skip: needsKey);

  test('a refused jam of the route: its streets are left out as before', () async {
    final engine = JamEngine(refusedLat: 46.0);
    final client = tomtom();
    final plan = await RoutingService(client, null, OfflineRouter(engine), TrafficJamsService(client))
        .plan(from, to, mode: RouteMode.normal, maxDetourPercent: 10);
    expect(plan.chosen.travelTimeSeconds, 720);
    expect(engine.requests.where((r) => r.containsKey('exclude_locations')), hasLength(1));
  }, skip: needsKey);

  test('jams are reused later only as TomTom allows', () async {
    Duration d(String? control, [String? age]) => TrafficJamsService.reusableFor(
        {'cache-control': ?control, 'age': ?age});
    expect(d(null), Duration.zero);
    expect(d('no-store, max-age=60'), Duration.zero);
    expect(d('public, max-age=60', '20'), const Duration(seconds: 40));
    expect(d('max-age=3600'), const Duration(minutes: 2));
  });

  test('one request per calculation, one more for the next without a cache header', () async {
    for (final (headers, expected) in [(<String, String>{}, 2), ({'cache-control': 'max-age=60'}, 1)]) {
      var calls = 0;
      final jams = TrafficJamsService(MockClient((_) async {
        calls++;
        return http.Response('{"incidents": []}', 200, headers: headers);
      }));
      final calculation = JamCalculation();
      await jams.around(const [from, to], calculation: calculation);
      await jams.around(const [from, to], calculation: calculation);
      expect(calls, 1);
      await jams.around(const [from, to], calculation: JamCalculation());
      expect(calls, expected);
    }
  }, skip: needsKey);
}
