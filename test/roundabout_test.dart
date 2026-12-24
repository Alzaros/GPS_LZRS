import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/maneuver_arrow.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/services/mixed_route.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:material_ui/material_ui.dart';

/// Point [x] meters east and [y] meters north of (45, 0).
LatLon at(double x, double y) => LatLon(45 + y / 111195, x / (111195 * math.cos(45 * math.pi / 180)));

/// Northbound road, 20 m wide roundabout driven counter-clockwise from the
/// south to [turn] degrees clockwise from straight ahead, then 300 m more.
(List<LatLon>, double) roundabout(double turn) {
  final pts = [at(0, -300), at(0, -100), at(0, -20)];
  for (var a = 170.0; a > turn; a -= 15) {
    pts.add(at(20 * math.sin(a * math.pi / 180), 20 * math.cos(a * math.pi / 180)));
  }
  final x = math.sin(turn * math.pi / 180), y = math.cos(turn * math.pi / 180);
  pts.add(at(20 * x, 20 * y));
  final exit = cumulativeDistances(pts).last;
  pts.addAll([at(60 * x, 60 * y), at(320 * x, 320 * y)]);
  return (pts, exit);
}

RouteResult route(List<LatLon> pts, List<Maneuver> maneuvers) => RouteResult(
    label: 'x',
    points: pts,
    travelTimeSeconds: 60,
    trafficDelaySeconds: 0,
    lengthMeters: cumulativeDistances(pts).last,
    motorwayMeters: 0,
    hasToll: false,
    maneuvers: maneuvers,
    traffic: const []);

void main() {
  test('exit number and place from the on-device engine', () {
    final json = jsonDecode(File('test/fixtures/valhalla_route.json').readAsStringSync()) as Map<String, dynamic>;
    final r = OfflineRouter.parseTrip(json['trip'] as Map<String, dynamic>, null, 'x');
    final rings = r.maneuvers.where((m) => m.maneuver.startsWith('ROUNDABOUT')).toList();
    expect(rings, isNotEmpty);
    for (final m in rings) {
      expect(m.roundaboutExit, 2);
      expect(m.exitMeters, greaterThan(m.offsetMeters));
      expect(m.exitMeters, lessThan(m.offsetMeters + 150));
    }
    expect(r.maneuvers.where((m) => !m.maneuver.startsWith('ROUNDABOUT')).every((m) => m.roundaboutExit == null), isTrue);
  });

  test('the exit is found from the shape of a TomTom route', () {
    for (final turn in [0.0, -45.0, -90.0]) {
      final (pts, exit) = roundabout(turn);
      expect(roundaboutEnd(pts, cumulativeDistances(pts), 280), closeTo(exit, 12), reason: '$turn');
    }
    final straight = [for (var i = 0; i < 20; i++) at(0, i * 20)];
    expect(roundaboutEnd(straight, cumulativeDistances(straight), 100), isNull);
  });

  test('the roundabout stays on the banner until its exit', () {
    final (pts, exit) = roundabout(0);
    final ring = Maneuver(280, 'ROUNDABOUT_CROSS', 'ring', roundaboutExit: 2, exitMeters: exit);
    final r = route(pts, [ring, const Maneuver(500, 'TURN_LEFT', 'left')]);
    GuidanceState drive(double meters) =>
        GuidanceState.compute(pointAt(r, meters), r, lastAlong: meters);
    expect(drive(100).distanceToNext, closeTo(180, 2));
    final inside = drive(300);
    expect(inside.next, ring);
    expect(inside.distanceToNext, closeTo(exit - 300, 2));
    expect(drive(exit + 10).next!.maneuver, 'TURN_LEFT');

    // An instruction before the exit is not hidden.
    final close = route(pts, [ring, const Maneuver(310, 'TURN_LEFT', 'left')]);
    expect(GuidanceState.compute(pointAt(r, 300), close, lastAlong: 300).next!.maneuver, 'TURN_LEFT');
  });

  test('number and exit survive a trimmed or joined route', () {
    final (pts, exit) = roundabout(0);
    final r = route(pts, [Maneuver(280, 'ROUNDABOUT_CROSS', 'ring', roundaboutExit: 2, exitMeters: exit)]);
    final inside = remainingRoute(r, 300)!.maneuvers.single;
    expect(inside.roundaboutExit, 2);
    expect(inside.offsetMeters, 0);
    expect(inside.exitMeters, closeTo(exit - 300, 0.1));
    final joined = joinRoutes(r, r).maneuvers.last;
    expect(joined.roundaboutExit, 2);
    expect(joined.exitMeters, closeTo(exit + r.cumulated.last, 0.1));
  });

  test('a route cut and joined inside a roundabout shows no exit number', () {
    final (pts, exit) = roundabout(0);
    final r = route(pts, [Maneuver(280, 'ROUNDABOUT_CROSS', 'ring', roundaboutExit: 2, exitMeters: exit)]);
    final before = sliceRoute(r, 0, 300)!, after = sliceRoute(r, 300, r.cumulated.last)!;
    expect(before.maneuvers.single.roundaboutExit, isNull);
    expect(joinRoutes(before, after).maneuvers.map((m) => m.roundaboutExit), everyElement(isNull));
  });

  testWidgets('drawn for roundabouts only, without a number when unknown', (tester) async {
    Future<void> show(Maneuver m) => tester.pumpWidget(MaterialApp(
        home: Center(child: ManeuverArrow(m, size: 44, roundaboutSize: 80))));
    final ring = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is RoundaboutPainter);
    int? shown() => (tester.widget<CustomPaint>(ring).painter! as RoundaboutPainter).exit;

    await show(const Maneuver(0, 'ROUNDABOUT_LEFT', '', roundaboutExit: 3));
    expect(shown(), 3);
    expect(find.bySemanticsLabel('Rond-point, sortie 3'), findsOneWidget);
    await show(const Maneuver(0, 'ROUNDABOUT_LEFT', ''));
    expect(shown(), isNull);
    await show(const Maneuver(0, 'TURN_LEFT', ''));
    expect(ring, findsNothing);
    expect(find.byIcon(Icons.turn_left), findsOneWidget);
  });
}

LatLon pointAt(RouteResult r, double meters) =>
    sliceLine(r.points, r.cumulated, meters, r.cumulated.last).first;
