import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/signals.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('Niort - Saintes distance is about 65 km', () {
    final d = distanceMeters(const LatLon(46.3237, -0.4588), const LatLon(45.7464, -0.6333));
    expect(d, closeTo(65500, 2000));
  });

  test('projection onto a polyline', () {
    const line = [LatLon(46.0, 0.0), LatLon(46.0, 0.01), LatLon(46.0, 0.02)];
    final p = projectOnPolyline(const LatLon(46.0001, 0.015), line);
    expect(p.distanceToLine, closeTo(11, 2));
    expect(p.alongMeters, closeTo(1158, 20));
  });

  test('formatting', () {
    expect(formatDistance(842), '840 m');
    expect(formatDistance(2345), '2,3 km');
    expect(formatDistance(996), '1,0 km');
    expect(formatDuration(3720), '1 h 02');
  });

  Map<String, dynamic> fakeRoute(int seconds, double motorwayFraction) {
    final points = [for (var i = 0; i <= 10; i++) {'latitude': 46.0, 'longitude': i * 0.01}];
    return {
      'routes': [
        {
          'summary': {'lengthInMeters': 7700, 'travelTimeInSeconds': seconds, 'trafficDelayInSeconds': 0},
          'legs': [{'points': points}],
          'sections': [
            if (motorwayFraction > 0)
              {'sectionType': 'MOTORWAY', 'startPointIndex': 0, 'endPointIndex': (10 * motorwayFraction).round()},
            {'sectionType': 'TRAFFIC', 'startPointIndex': 5, 'endPointIndex': 6, 'delayInSeconds': 240, 'simpleCategory': 'JAM'},
          ],
          'guidance': {
            'instructions': [
              {'routeOffsetInMeters': 0, 'maneuver': 'DEPART', 'message': 'Partez'},
              {'routeOffsetInMeters': 3000, 'maneuver': 'TURN_LEFT', 'message': 'Tournez à gauche'},
            ]
          },
        }
      ]
    };
  }

  test('small roads keeps the least-motorway variant within the detour limit', () async {
    final client = MockClient((req) async {
      final q = req.url.queryParametersAll;
      final thrilling = q['routeType']!.first == 'thrilling';
      final noMotorway = q['avoid']!.contains('motorways');
      final body = !thrilling && !noMotorway
          ? fakeRoute(3600, 0.8) // fastest, 80% motorway
          : thrilling && noMotorway
              ? fakeRoute(3600 + 25 * 60, 0) // too long
              : thrilling
                  ? fakeRoute(3600 + 8 * 60, 0.1)
                  : fakeRoute(3600 + 12 * 60, 0);
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
    });
    final service = RoutingService(client);
    // Run with --dart-define=TOMTOM_KEY=test; without it, only the missing-key error is checked.
    try {
      final plan = await service.plan(const LatLon(46, 0), const LatLon(46, 0.1),
          mode: RouteMode.chill, maxDetourPercent: 15);
      expect(plan.chosen.travelTimeSeconds, 3600 + 8 * 60);
      expect(plan.chosen.motorwayShare, lessThan(0.2));
      final g = GuidanceState.compute(const LatLon(46.0, 0.005), plan.chosen);
      expect(g.next!.maneuver, 'TURN_LEFT');
      expect(plan.chosen.traffic.single.delaySeconds, 240);
    } on RoutingException catch (e) {
      expect(e.message, contains('Clé TomTom manquante'));
    }
  });

  test('Normal prefers a smoother alternative over one with many traffic lights', () async {
    Map<String, dynamic> route(int seconds, double lat) => {
          'summary': {'lengthInMeters': 7000, 'travelTimeInSeconds': seconds, 'trafficDelayInSeconds': 0},
          'legs': [
            {'points': [for (var i = 0; i <= 10; i++) {'latitude': lat, 'longitude': -0.60 - i * 0.01}]}
          ],
        };
    // Route A (lat 44.84) is 60 s faster but crosses 6 junctions with lights.
    // Route B (lat 44.85) has a single stop sign.
    final elements = [
      for (var i = 1; i <= 6; i++) {'lat': 44.84, 'lon': -0.60 - i * 0.015, 'tags': {'highway': 'traffic_signals'}},
      {'lat': 44.85, 'lon': -0.65, 'tags': {'highway': 'stop'}},
    ];
    final client = MockClient((req) async {
      if (req.url.host == 'overpass-api.de') {
        return http.Response.bytes(utf8.encode(jsonEncode({'elements': elements})), 200);
      }
      return http.Response.bytes(
          utf8.encode(jsonEncode({'routes': [route(1200, 44.84), route(1260, 44.85)]})), 200);
    });
    final service = RoutingService(client, SignalsService(client));
    final plan = await service.plan(const LatLon(44.84, -0.60), const LatLon(44.84, -0.70),
        mode: RouteMode.normal, maxDetourPercent: 0);
    expect(plan.chosen.travelTimeSeconds, 1260);
    expect(plan.chosen.controls!.stops, 1);
    expect(plan.chosen.controls!.signals, 0);
  });
}
