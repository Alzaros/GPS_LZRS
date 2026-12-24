import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/services/driving_pace.dart';
import 'package:gps_lzrs/services/mixed_route.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const needsKey = String.fromEnvironment('TOMTOM_KEY') == '' ? 'needs --dart-define=TOMTOM_KEY=test' : false;

/// 30 km straight east: 5 km of town at 30 km/h (600 s), 10 km of road at
/// 72 km/h (500 s), 15 km of motorway at 120 km/h (450 s), plus [jam] seconds
/// on the road between 8 and 9 km.
RouteResult trip({int jam = 0}) {
  const lat = 46.0;
  final perDegree = distanceMeters(const LatLon(lat, 0), const LatLon(lat, 1));
  final points = [for (var m = 0; m <= 30000; m += 50) LatLon(lat, m / perDegree)];
  return RouteResult(
    label: 'x',
    points: points,
    travelTimeSeconds: 1550 + jam,
    trafficDelaySeconds: jam,
    lengthMeters: 30000,
    motorwayMeters: 15000,
    hasToll: false,
    maneuvers: [
      const Maneuver(5000, 'TURN_LEFT', 'a', seconds: 600),
      Maneuver(15000, 'TURN_RIGHT', 'b', seconds: 1100.0 + jam),
      Maneuver(30000, 'ARRIVE', 'c', seconds: 1550.0 + jam),
    ],
    traffic: [if (jam > 0) TrafficSection(8000, jam, 'JAM', 9000)],
    speedLimits: const [SpeedLimitSection(0, 5000, 50), SpeedLimitSection(5000, 15000, 80)],
    motorwayRanges: const [(15000, 30000)],
  );
}

/// Drives [route] with a fix every second (none while standing still, like
/// the iPhone), [pace] times slower than forecast. The route is refreshed
/// every minute as in Normal. [stops]: seconds stopped at a given meter.
Map<RoadKind, Measured> drive(RouteResult route,
    {double Function(double along)? pace, Map<double, int> stops = const {}, double noise = 0, bool refresh = true}) {
  final recorder = PaceRecorder();
  var time = DateTime(2026, 1, 1, 8);
  var shown = route;
  var shownFrom = 0.0, along = 0.0;
  var fixes = 0;
  final left = Map.of(stops);
  while (along < 29950) {
    final speed = 10 / (route.profile.between(along, along + 10) * (pace?.call(along) ?? 1));
    along += speed;
    time = time.add(const Duration(seconds: 1));
    for (final at in left.keys.toList()) {
      if (along >= at) time = time.add(Duration(seconds: left.remove(at)!));
    }
    if (++fixes % 60 == 0 && refresh) {
      // Asked for 3 seconds ago, the time TomTom takes to answer.
      shownFrom = along - 3 * speed;
      shown = remainingRoute(route, shownFrom)!;
    }
    final base = sliceLine(route.points, route.cumulated, along + (fixes.isEven ? noise : -noise), 30000).first;
    final position = LatLon(base.lat + noise / 111000, base.lon);
    final g = GuidanceState.compute(position, shown, lastAlong: along - shownFrom);
    recorder.add(position, time, shown,
        along: g.alongMeters, distanceToRoute: g.distanceToRoute, speedKmh: speed * 3.6);
  }
  return recorder.take();
}

double ratio(Map<RoadKind, Measured> m, RoadKind k) => m[k]!.real / m[k]!.forecast;

void main() {
  tearDown(() => DrivingPace.current = DrivingPace());

  group('time along the route', () {
    test('follows the instructions, not the distance', () {
      final r = trip();
      expect(r.secondsLeft(0), 1550);
      expect(r.secondsLeft(5000), closeTo(950, 1)); // 1292 by distance
      expect(r.secondsLeft(15000), closeTo(450, 1));
      expect(r.secondsLeft(r.cumulated.last), 0);
    });

    test('the delay of a jam is on the jam', () {
      final r = trip(jam: 300);
      expect(r.profile.between(8000, 9000), closeTo(350, 2));
      expect(r.profile.between(5000, 8000), closeTo(150, 2));
      expect(r.secondsLeft(0), 1850);
    });

    test('without instruction times, shared out by speed limit', () {
      final r = RouteResult(
          label: 'x', points: trip().points, travelTimeSeconds: 1000, trafficDelaySeconds: 0,
          lengthMeters: 30000, motorwayMeters: 0, hasToll: false, maneuvers: const [], traffic: const [],
          speedLimits: const [SpeedLimitSection(0, 15000, 50), SpeedLimitSection(15000, 30000, 100)]);
      expect(r.secondsLeft(15000), closeTo(333, 2));
    });

    test('a part cut out of a route, then joined back, keeps its times', () {
      final r = trip();
      final a = sliceRoute(r, 0, 10000)!, b = sliceRoute(r, 10000, r.cumulated.last)!;
      expect(a.travelTimeSeconds, closeTo(850, 1));
      final joined = joinRoutes(a, b);
      expect(joined.travelTimeSeconds, closeTo(1550, 2));
      expect(joined.secondsLeft(15000), closeTo(450, 2));
    });

    test('what is left of a route keeps its own time', () {
      final rest = remainingRoute(trip(), 5000)!;
      expect(rest.travelTimeSeconds, closeTo(950, 1));
      expect(rest.secondsLeft(10000), closeTo(450, 1));
    });
  });

  group('measuring a trip', () {
    test('a driver on time measures 1 everywhere', () {
      final m = drive(trip());
      for (final k in RoadKind.values) {
        expect(ratio(m, k), closeTo(1, 0.02), reason: k.name);
      }
    });

    test('each kind of road has its own pace, GPS noise or not', () {
      double pace(double along) => along < 5000 ? 1.2 : along < 15000 ? 0.95 : 1.05;
      for (final noise in [0.0, 6.0]) {
        final m = drive(trip(), pace: pace, noise: noise);
        expect(ratio(m, RoadKind.town), closeTo(1.2, 0.03));
        expect(ratio(m, RoadKind.country), closeTo(0.95, 0.03));
        expect(ratio(m, RoadKind.motorway), closeTo(1.05, 0.03));
      }
    });

    test('red lights count, a break does not', () {
      final lights = drive(trip(), stops: {1000: 40, 2500: 50, 4000: 30});
      expect(ratio(lights, RoadKind.town), closeTo(720 / 600, 0.03));
      final pause = drive(trip(), stops: {20000: 900});
      expect(ratio(pause, RoadKind.motorway), closeTo(1, 0.02));
    });

    test('a jam does not count, however long', () {
      final m = drive(trip(jam: 300), pace: (a) => a > 8000 && a < 9000 ? 2.0 : 1.0, refresh: false);
      expect(ratio(m, RoadKind.country), closeTo(1, 0.02));
    });

    test('nothing is measured off the route or without live traffic', () {
      final recorder = PaceRecorder();
      final r = trip();
      for (var i = 0; i < 100; i++) {
        recorder.add(r.points[i], DateTime(2026).add(Duration(seconds: i * 5)), r,
            along: r.cumulated[i], distanceToRoute: 200, speedKmh: 40);
      }
      final legal = trip()..liveTraffic = false;
      for (var i = 0; i < 100; i++) {
        recorder.add(r.points[i], DateTime(2026).add(Duration(seconds: i * 5)), legal,
            along: r.cumulated[i], distanceToRoute: 0, speedKmh: 40);
      }
      expect(recorder.take(), isEmpty);
    });
  });

  group('learning', () {
    test('one short trip moves the times a little, habits move them fully', () {
      final pace = DrivingPace();
      void town(double seconds) => pace.learn({RoadKind.town: (real: seconds * 1.2, forecast: seconds)});
      town(600);
      expect(pace.factor(RoadKind.town), closeTo(1.05, 0.005));
      for (var i = 0; i < 60; i++) {
        town(600);
      }
      expect(pace.factor(RoadKind.town), closeTo(1.2, 0.015));
      expect(pace.factor(RoadKind.motorway), 1);
    });

    test('extreme or tiny measures are bounded', () {
      final pace = DrivingPace();
      pace.learn({RoadKind.town: (real: 500, forecast: 60)});
      expect(pace.stats, isEmpty);
      for (var i = 0; i < 100; i++) {
        pace.learn({RoadKind.country: (real: 36000, forecast: 3600)});
      }
      expect(pace.factor(RoadKind.country), 1.4);
    });

    test('kept on the phone: ratios and driving time only', () async {
      SharedPreferences.setMockInitialValues({});
      final pace = DrivingPace()..learn({RoadKind.town: (real: 1200, forecast: 1000)});
      await pace.save();
      final raw = (await SharedPreferences.getInstance()).getString('driving_pace_v1')!;
      expect((jsonDecode(raw) as Map).keys, ['town']);
      expect((jsonDecode(raw)['town'] as Map).keys, ['ratio', 'seconds']);
      expect((await DrivingPace.load()).factor(RoadKind.town), pace.factor(RoadKind.town));

      SharedPreferences.setMockInitialValues({'driving_pace_v1': 'broken'});
      expect((await DrivingPace.load()).stats, isEmpty);
    });
  });

  group('corrected times', () {
    final slowInTown = {RoadKind.town: const PaceStat(1.2, 36000)};

    test('only the roads concerned change, jams never', () {
      final r = trip()..applyPace(DrivingPace(stats: slowInTown));
      expect(r.travelTimeSeconds, 1550 + 120);
      expect(r.forecastSeconds, 1550);
      expect(r.secondsLeft(5000), closeTo(950, 1));
      final jammed = trip(jam: 300);
      final free = jammed.profile.between(8000, 9000);
      expect(jammed.profile.between(8000, 9000, DrivingPace(stats: {RoadKind.country: const PaceStat(1.3)})), free);
    });

    test('never faster than the legal limit', () {
      final r = trip()..applyPace(DrivingPace(stats: {RoadKind.motorway: const PaceStat(0.8, 36000)}));
      // 15 km at 130 km/h: 415 s, not 450 * 0.8 = 360 s.
      expect(r.secondsLeft(15000), closeTo(415, 1));
    });

    test('switched off: TomTom times', () {
      final r = trip()..applyPace(DrivingPace(stats: slowInTown, enabled: false));
      expect(r.travelTimeSeconds, 1550);
    });

    test('TomTom answers are corrected, and measured against the raw forecast', () async {
      DrivingPace.current = DrivingPace(stats: slowInTown);
      final t = trip();
      final client = MockClient((_) async => http.Response(
          jsonEncode({
            'routes': [
              {
                'summary': {'travelTimeInSeconds': 1550, 'trafficDelayInSeconds': 0, 'lengthInMeters': 30000},
                'legs': [
                  {'points': [for (final p in t.points) {'latitude': p.lat, 'longitude': p.lon}]},
                ],
                'sections': [
                  {'sectionType': 'SPEED_LIMIT', 'startPointIndex': 0, 'endPointIndex': 100, 'maxSpeedLimitInKmh': 50},
                  {'sectionType': 'SPEED_LIMIT', 'startPointIndex': 100, 'endPointIndex': 300, 'maxSpeedLimitInKmh': 80},
                  {'sectionType': 'MOTORWAY', 'startPointIndex': 300, 'endPointIndex': 600},
                ],
                'guidance': {
                  'instructions': [
                    {'routeOffsetInMeters': 5000, 'travelTimeInSeconds': 600, 'maneuver': 'TURN_LEFT', 'message': 'a'},
                    {'routeOffsetInMeters': 15000, 'travelTimeInSeconds': 1100, 'maneuver': 'TURN_LEFT', 'message': 'b'},
                    {'routeOffsetInMeters': 30000, 'travelTimeInSeconds': 1550, 'maneuver': 'ARRIVE', 'message': 'c'},
                  ],
                },
              },
            ],
          }),
          200));
      final plan = await RoutingService(client)
          .plan(t.points.first, t.points.last, mode: RouteMode.normal, maxDetourPercent: 0);
      expect(plan.chosen.travelTimeSeconds, closeTo(1670, 1));
      expect(plan.chosen.forecastSeconds, 1550);
      expect(plan.chosen.profile.between(0, 5000), closeTo(600, 1));
      // Same pace again: the measure stays 1.2 and does not add up.
      expect(ratio(drive(plan.chosen, pace: (a) => a < 5000 ? 1.2 : 1), RoadKind.town), closeTo(1.2, 0.03));
    }, skip: needsKey);

    test('corrected once only when TomTom leaves the speed limits out', () async {
      DrivingPace.current = DrivingPace(stats: {RoadKind.motorway: const PaceStat(1.2, 36000)});
      final t = trip();
      final client = MockClient((_) async => http.Response(
          jsonEncode({
            'routes': [
              {
                'summary': {'travelTimeInSeconds': 1550, 'trafficDelayInSeconds': 0, 'lengthInMeters': 30000},
                'legs': [
                  {'points': [for (final p in t.points) {'latitude': p.lat, 'longitude': p.lon}]},
                ],
                'sections': [
                  {'sectionType': 'MOTORWAY', 'startPointIndex': 300, 'endPointIndex': 600},
                ],
                'guidance': {
                  'instructions': [
                    {'routeOffsetInMeters': 15000, 'travelTimeInSeconds': 1100, 'maneuver': 'TURN_LEFT', 'message': 'b'},
                    {'routeOffsetInMeters': 30000, 'travelTimeInSeconds': 1550, 'maneuver': 'ARRIVE', 'message': 'c'},
                  ],
                },
              },
            ],
          }),
          200));
      final live = (await RoutingService(client).refresh(t, 0))!;
      expect(live.speedLimitAt(100), 50); // ours were kept
      expect(live.forecastSeconds, 1550);
      expect(live.travelTimeSeconds, closeTo(1640, 1));
    }, skip: needsKey);
  });
}
