import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/tolls.dart';

void main() {
  // Straight motorway with 5 stations, 10 km apart.
  final route = RouteResult(
    label: 'test',
    points: [for (var i = 0; i <= 50; i++) LatLon(45.0 + i * 0.009, -0.6)],
    travelTimeSeconds: 1800,
    trafficDelaySeconds: 0,
    lengthMeters: 50000,
    motorwayMeters: 50000,
    hasToll: true,
    maneuvers: const [],
    traffic: const [],
  );

  TollNetwork network(List<List<num>> tolls) => TollNetwork.fromJson({
        'id': 'test',
        'symmetric': true,
        'stations': [
          for (var i = 0; i < 5; i++)
            {'name': 'S$i', 'kind': 'exit', 'lat': 45.0 + i * 0.09, 'lon': -0.6, 'match': 'exit_ref'},
        ],
        'tolls': tolls,
      });

  test('finds the cheapest split with at most 3 stops', () {
    // Full trip S0->S4 costs 12; S0->S2 + S2->S4 costs 4 + 4.
    final net = network([
      [0, 4, 12], [0, 2, 4], [2, 4, 4], [0, 1, 3], [1, 4, 10], [0, 3, 9], [3, 4, 3],
      [1, 2, 2], [2, 3, 2], [1, 3, 5],
    ]);
    final plan = TollSaverService.bestPlan([net], route)!;
    expect(plan.fullPrice, 12);
    expect(plan.splitPrice, 8);
    expect(plan.stops.map((s) => s.name), ['S2']);
    expect(plan.saving, 4);
  });

  test('no suggestion when the saving is under 2 EUR', () {
    final net = network([
      [0, 4, 10], [0, 2, 4.5], [2, 4, 4.5],
    ]);
    expect(TollSaverService.bestPlan([net], route), isNull);
  });

  test('real ASF data: Saintes to Lormont saves money by exiting on the way', () {
    final json = jsonDecode(File('assets/tolls/asf_class1.json').readAsStringSync()) as Map<String, dynamic>;
    final nets = [for (final n in json['networks'] as List) TollNetwork.fromJson(n as Map<String, dynamic>)];
    final a10 = nets.firstWhere((n) => n.id == 'a10-a83-a837-a87');
    final names = ['Saintes', 'Pons', 'Mirambeau', 'St-Aubin-de-Blaye', 'Péage de Virsac', 'Lormont'];
    final pts = [
      for (final name in names) a10.stations.firstWhere((s) => s?.name == name)!.position,
    ];
    // Densify the polyline so every station is close to it.
    final line = <LatLon>[];
    for (var i = 0; i < pts.length - 1; i++) {
      for (var t = 0; t < 20; t++) {
        line.add(LatLon(pts[i].lat + (pts[i + 1].lat - pts[i].lat) * t / 20,
            pts[i].lon + (pts[i + 1].lon - pts[i].lon) * t / 20));
      }
    }
    line.add(pts.last);
    final r = RouteResult(
      label: 'A10', points: line, travelTimeSeconds: 3600, trafficDelaySeconds: 0,
      lengthMeters: 110000, motorwayMeters: 110000, hasToll: true, maneuvers: const [], traffic: const [],
    );
    final plan = TollSaverService.bestPlan(nets, r);
    expect(plan, isNotNull);
    // ignore: avoid_print
    print('full ${plan!.fullPrice} split ${plan.splitPrice} via ${plan.stops.map((s) => s.name).toList()}');
    expect(plan.saving, greaterThanOrEqualTo(2));
  });
}
