import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/route_line.dart';
import 'package:gps_lzrs/services/routing.dart';

RouteResult route(List<LatLon> points) => RouteResult(
    label: 'x',
    points: points,
    travelTimeSeconds: 1000,
    trafficDelaySeconds: 0,
    lengthMeters: cumulativeDistances(points).last,
    motorwayMeters: 0,
    hasToll: false,
    maneuvers: const [],
    traffic: const []);

void main() {
  test('the drawn line starts at the car all along a long route', () {
    // Niort - Bordeaux like: goes south, with long east-west parts.
    final r = route([
      for (var i = 0; i <= 200; i++) LatLon(46.3 - i * 0.0075, (i ~/ 10).isEven ? -0.4 : -0.6),
    ]);
    RouteLineCut? cut;
    double? along;
    for (var d = 0.0; d < r.cumulated.last - 100; d += 90) {
      final car = sliceLine(r.points, r.cumulated, d, d + 1).first;
      along = GuidanceState.compute(car, r, lastAlong: along ?? 0).alongMeters;
      expect(along, closeTo(d, 5));
      cut = RouteLineCut.at(along, cut);
      final near = cut.near(r.points, r.cumulated), far = cut.far(r.points, r.cumulated);
      expect(distanceMeters(near.first, car), lessThan(5));
      if (far.isNotEmpty) expect(distanceMeters(near.last, far.first), lessThan(1));
    }
  });

  test('the far part is only sent again every few kilometers', () {
    RouteLineCut? cut;
    final splits = <double>{};
    for (var d = 0.0; d <= 100000; d += 30) {
      cut = RouteLineCut.at(d, cut);
      expect(cut.from, d);
      expect(cut.split - d, inInclusiveRange(RouteLineCut.minNearMeters, RouteLineCut.nearMeters));
      splits.add(cut.split);
    }
    expect(splits.length, lessThan(45));
  });

  test('way back on the same road: the passage being driven is kept', () {
    final r = route([
      for (var i = 0; i <= 20; i++) LatLon(46, i * 0.001),
      for (var i = 19; i >= 0; i--) LatLon(46.00005, i * 0.001), // 5 m beside
    ]);
    // GPS slightly closer to the way back.
    const car = LatLon(46.00004, 0.005);
    expect(GuidanceState.compute(car, r).alongMeters, greaterThan(2000));
    expect(GuidanceState.compute(car, r, lastAlong: 370).alongMeters, closeTo(386, 5));
    expect(GuidanceState.compute(car, r, lastAlong: 2600).alongMeters, greaterThan(2600));
  });

  test('after a GPS gap the car is found again further on', () {
    final r = route([for (var i = 0; i <= 100; i++) LatLon(46, i * 0.001)]);
    final along = GuidanceState.compute(const LatLon(46, 0.08), r, lastAlong: 500).alongMeters;
    expect(along, closeTo(r.cumulated[80], 2));
  });

  test('jams and danger zones already driven are not drawn', () {
    expect(stretchesAhead([(100, 200), (300, 500), (800, 900)], 400), [(400, 500), (800, 900)]);
  });
}
