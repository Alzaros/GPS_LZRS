import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/demo_roads.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/routing.dart';

void main() {
  test('preview router follows Bordeaux streets with three choices', () {
    final roads = DemoRoads.parse(
        jsonDecode(File('web/preview/roads.json').readAsStringSync()) as Map<String, dynamic>);
    const gambetta = LatLon(44.8412, -0.5800), bassins = LatLon(44.8659, -0.5552);
    final sw = Stopwatch()..start();
    final routes = roads.routes(gambetta, bassins, RouteMode.fast, const RouteAvoid());
    sw.stop();
    expect(routes, isNotEmpty);
    final r = routes.first;
    // Gambetta -> Bassins à flot is about 3.5 km as the crow flies.
    expect(r.lengthMeters, inInclusiveRange(3000, 8000));
    expect(r.maneuvers.length, greaterThan(2));
    expect(distanceMeters(r.points.last, bassins), lessThan(300));
    expect(sw.elapsedMilliseconds, lessThan(3000));
  });
}
