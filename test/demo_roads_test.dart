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
    final routes = roads.routes(gambetta, bassins, RouteMode.normal, const RouteAvoid());
    sw.stop();
    expect(routes, isNotEmpty);
    final r = routes.first;
    // Gambetta -> Bassins à flot is about 3.5 km as the crow flies.
    expect(r.lengthMeters, inInclusiveRange(3000, 8000));
    expect(r.maneuvers.length, greaterThan(2));
    expect(distanceMeters(r.points.last, bassins), lessThan(300));
    expect(sw.elapsedMilliseconds, lessThan(3000));
  });

  test('each mode gives its own three routes, at realistic city times', () {
    final roads = DemoRoads.parse(
        jsonDecode(File('web/preview/roads.json').readAsStringSync()) as Map<String, dynamic>);
    const gambetta = LatLon(44.8412, -0.5800), merignac = LatLon(44.8386, -0.6455);
    List<String> sig(RouteMode m) => [
          for (final r in roads.routes(gambetta, merignac, m, const RouteAvoid()))
            '${r.lengthMeters.round()}/${r.travelTimeSeconds}'
        ];
    for (final m in RouteMode.values) {
      expect(sig(m).length, 3, reason: m.name);
    }
    expect(sig(RouteMode.chill), isNot(sig(RouteMode.normal)));
    // About 6 km across town: realistic city time, not legal-speed time.
    final fastest = roads
        .routes(gambetta, merignac, RouteMode.normal, const RouteAvoid())
        .map((r) => r.travelTimeSeconds)
        .reduce((a, b) => a < b ? a : b);
    expect(fastest, inInclusiveRange(14 * 60, 25 * 60));
  });

  test('preview search finds any street by name', () {
    final roads = DemoRoads.parse(
        jsonDecode(File('web/preview/roads.json').readAsStringSync()) as Map<String, dynamic>);
    final hits = roads.findStreets('3 rue de la paix');
    expect(hits.map((h) => h.$1), contains('Rue de la Paix'));
    expect(roads.findStreets('fondaudege').single.$1, 'Rue Fondaudège');
  });
}
