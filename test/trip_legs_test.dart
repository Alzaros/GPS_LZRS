import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/tolls.dart';
import 'package:gps_lzrs/services/trip_legs.dart';
import 'package:gps_lzrs/services/trip_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'live_reroute_test.dart' show MapEngine;

Place place(String name, double lat, double lon) => Place(name, '', LatLon(lat, lon));

/// Straight road from [a] to [b], a point every 1/100 of it.
RouteResult road(LatLon a, LatLon b, {int seconds = 600, double euros = 0}) {
  final pts = [
    for (var i = 0; i <= 100; i++) LatLon(a.lat + (b.lat - a.lat) * i / 100, a.lon + (b.lon - a.lon) * i / 100),
  ];
  final m = cumulativeDistances(pts).last;
  return RouteResult(
    label: 'x',
    points: pts,
    travelTimeSeconds: seconds,
    trafficDelaySeconds: 60,
    lengthMeters: m,
    motorwayMeters: 0,
    hasToll: euros > 0,
    maneuvers: [Maneuver(m / 2, 'TURN_LEFT', 'turn', seconds: seconds / 2), Maneuver(m, 'ARRIVE', 'there')],
    traffic: [TrafficSection(m / 4, 60, 'JAM', m / 3)],
  )..toll = TollCost(euros);
}

void main() {
  const a = LatLon(46, 0), b = LatLon(46, 0.1), c = LatLon(46.1, 0.1);
  final stop = place('Boulangerie', 46, 0.1);

  group('joined trip', () {
    test('adds up the legs and announces the stop instead of an arrival', () {
      final first = road(a, b, euros: 2), second = road(b, c, seconds: 900, euros: 3.5);
      final trip = joinTrip([first, second], [stop]);
      final at = first.cumulated.last;
      expect(trip.stopMeters.single, closeTo(at, 0.1));
      expect(trip.travelTimeSeconds, 1500);
      expect(trip.trafficDelaySeconds, 120);
      expect(trip.toll!.euros, 5.5);
      expect(trip.lengthMeters, closeTo(trip.cumulated.last, 5));
      expect(trip.maneuvers.map((m) => m.maneuver), ['TURN_LEFT', 'WAYPOINT', 'TURN_LEFT', 'ARRIVE']);
      expect(trip.maneuvers[1].message, contains('Boulangerie'));
      expect(trip.maneuvers[1].seconds, 600);
      expect(trip.traffic.last.startMeters, closeTo(at + second.lengthMeters / 4, 5));
      expect(trip.secondsLeft(0, to: at), closeTo(600, 2));
      expect(trip.liveTraffic, isTrue);
      expect(joinTrip([first, second..liveTraffic = false], [stop]).liveTraffic, isFalse);
    });

    test('legs that do not quite touch keep their offsets right', () {
      final other = road(const LatLon(46.0005, 0.1), c); // 55 m away
      final trip = joinTrip([road(a, b), other], [stop]);
      final turn = trip.maneuvers.lastWhere((m) => m.maneuver == 'TURN_LEFT');
      final on = projectOnPolyline(other.points[50], trip.points, cumulated: trip.cumulated);
      expect(turn.offsetMeters, closeTo(on.alongMeters, 2));
    });

    test('other choices change one leg at a time', () {
      final p1 = RoutePlan(road(a, b), road(a, b, seconds: 500), [road(a, b, seconds: 700)]);
      final only = road(b, c);
      final plan = joinPlans([p1, RoutePlan(only, only)], [stop]);
      expect(plan.chosen.travelTimeSeconds, 1200);
      expect(plan.fastest.travelTimeSeconds, 1100);
      expect(plan.alternatives.map((r) => r.travelTimeSeconds), [1300]);
      final same = joinPlans([RoutePlan(only, only), RoutePlan(only, only)], [stop]);
      expect(identical(same.chosen, same.fastest), isTrue);
    });
  });

  group('on the way', () {
    // Out and back on the same road, the stop at the far end.
    final trip = joinTrip([road(a, b), road(b, a)], [stop]);
    final at = trip.stopMeters.single;

    test('the way back does not count before the stop is reached', () {
      const half = LatLon(46, 0.05);
      expect(GuidanceState.compute(half, trip, lastAlong: at / 2 - 50, until: at).alongMeters, closeTo(at / 2, 20));
      // Car turning round: still on the way out, never past the stop.
      final g = GuidanceState.compute(half, trip, lastAlong: at - 200, until: at);
      expect(g.alongMeters, lessThan(at));
      // Once reached, the way back is followed.
      final back = GuidanceState.compute(half, trip, lastAlong: at * 1.5 - 50);
      expect(back.alongMeters, closeTo(at * 1.5, 20));
    });

    test('a road crossed after the stop does not skip it', () {
      final loop = joinTrip([road(a, b), road(b, c)], [stop]);
      final g = GuidanceState.compute(const LatLon(46.05, 0.1), loop, lastAlong: 3000, until: loop.stopMeters.single);
      expect(g.distanceToRoute, greaterThan(1000)); // off the route: back to the stop
    });

    test('reached by driving past, parking next to it, or a long halt nearby', () {
      const near = LatLon(46.001, 0.099); // about 135 m
      expect(stopReached(b, trip, at, at - 20, speedKmh: 50), isTrue);
      expect(stopReached(near, trip, at, at - 100, speedKmh: 40), isFalse);
      expect(stopReached(near, trip, at, at - 100, speedKmh: 3), isTrue);
      expect(stopReached(near, trip, at, at - 2000, speedKmh: 3), isFalse); // only close as the crow flies
      expect(stopReached(const LatLon(46.003, 0.1), trip, at, at - 200, parked: true), isTrue);
      expect(stopReached(a, trip, at, 0, parked: true), isFalse);
    });

    test('the next stop is found among those left', () {
      final two = joinTrip([road(a, b), road(b, c), road(c, a)], [stop, place('Garage', 46.1, 0.1)]);
      expect(two.nextStopMeters(2), two.stopMeters[0]);
      expect(two.nextStopMeters(1), two.stopMeters[1]);
      expect(two.nextStopMeters(0), isNull);
      expect(two.nextStopMeters(3), isNull);
    });
  });

  group('planned with the engine', () {
    const from = LatLon(46, 0), to = LatLon(46, 1.3);
    final stops = [place('A', 46.1, 0.4), place('B', 46, 0.9)];
    RoutingService service(MapEngine e) =>
        RoutingService(MockClient((_) async => http.Response('', 503)), null, OfflineRouter(e));

    test('both modes go through every stop, in order', () async {
      final plans = await service(MapEngine()).planAll(from, to,
          mode: RouteMode.normal, maxDetourPercent: 40, avoidFor: (_) => const RouteAvoid(), stops: stops);
      expect(plans.keys, RouteMode.values);
      for (final plan in plans.values) {
        for (final r in plan.options) {
          expect(r.stops, stops);
          for (final (i, s) in stops.indexed) {
            final p = projectOnPolyline(s.position, r.points, cumulated: r.cumulated);
            expect(p.distanceToLine, lessThan(5));
            expect(p.alongMeters, closeTo(r.stopMeters[i], 5));
          }
        }
      }
      expect(plans[RouteMode.chill]!.chosen.travelTimeSeconds,
          lessThanOrEqualTo(plans[RouteMode.chill]!.fastest.travelTimeSeconds * 1.4 + 3));
    });

    test('off the route: only the way to the next stop is planned again', () async {
      final e = MapEngine();
      final s = service(e);
      final current =
          (await s.planTrip(from, stops, to, mode: RouteMode.normal, maxDetourPercent: 0)).chosen;
      e.requests.clear();
      const car = LatLon(46.05, 0.6); // A is behind
      final plan = await s.planTrip(car, stops.sublist(1), to,
          mode: RouteMode.normal, maxDetourPercent: 0, current: current, keepNextLegs: true);
      expect(e.requests, isNotEmpty);
      expect(e.requests.every((r) => ((r['locations'] as List).last as Map)['lon'] == 0.9), isTrue);
      expect(identical(plan.chosen.legs.last, current.legs.last), isTrue);
      expect(plan.chosen.stops.single.name, 'B');
    });

    test('Balade: the time already spent is not granted again', () async {
      final s = service(MapEngine());
      final fast = (await s.planTrip(from, stops, to, mode: RouteMode.normal, maxDetourPercent: 0)).chosen;
      final spent = await s.planTrip(from, stops, to,
          mode: RouteMode.chill, maxDetourPercent: 40, arriveWithinSeconds: 0, current: fast);
      expect(spent.chosen.travelTimeSeconds, closeTo(fast.travelTimeSeconds, 5));
    });
  });

  test('a trip cut short keeps the stops left, older ones have none', () {
    final json = SavedTrip(
      destination: place('Niort', 46.3, -0.46),
      stops: [stop],
      mode: RouteMode.normal,
      avoids: const {},
      startedAt: DateTime(2026),
      lastSeen: DateTime(2026),
      plannedSeconds: 1,
    ).toJson();
    expect(SavedTrip.fromJson(json).stops.single.name, 'Boulangerie');
    expect(SavedTrip.fromJson(json..remove('stops')).stops, isEmpty);
  });
}
