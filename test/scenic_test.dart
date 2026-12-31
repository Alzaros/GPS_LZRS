import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/scenic.dart';
import 'package:valhalla_router/valhalla_router.dart';

/// 10 km going east from (45, 0), a point every 50 m, waving by [amplitude]
/// meters every [wave] meters.
List<LatLon> road({double amplitude = 0, double wave = 600, double km = 10, double lat = 45}) => [
      for (var m = 0.0; m <= km * 1000; m += 50)
        LatLon(lat + amplitude * math.sin(m / wave * 2 * math.pi) / 111195,
            m / (111195 * math.cos(lat * math.pi / 180))),
    ];

/// Grid of one degree around (45, 0) with the same [cell] everywhere, or
/// [cellAt] (row, column).
NatureGrid grid({int cell = 0, int Function(int, int)? cellAt}) => NatureGrid(44.5, -0.5, 0.002, 0.0025, 500, 400,
    Uint8List.fromList([for (var r = 0; r < 500; r++) for (var c = 0; c < 400; c++) cellAt?.call(r, c) ?? cell]));

const woods = 7, river = 3 << 3, houses = 4 << 5, town = 7 << 5;

double pretty(List<LatLon> points, {NatureGrid? on, List<(double, double)> major = const [], List<(double, double)> primary = const []}) =>
    Scenery.of(points, cumulativeDistances(points), grid: on, major: major, primary: primary).prettiness!;

/// Two parallel roads: the engine takes the straight one unless enough of it
/// is declared slow.
class TwoRoads extends ValhallaRouter {
  final straight = road(), winding = road(amplitude: 60, lat: 45.05);
  final requests = <Map<String, dynamic>>[];
  final bool refuseLines;
  TwoRoads({this.refuseLines = false});

  @override
  Future<bool> open() async => true;

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async {
    requests.add(request);
    final lines = (request['linear_cost_factors'] as List? ?? const []).cast<Map<String, dynamic>>();
    if (refuseLines && lines.isNotEmpty) {
      throw PlatformException(code: 'valhalla', message: 'Failed to edge walk line feature');
    }
    var straightCost = 600.0;
    for (final l in lines) {
      final points = decodePolyline6(l['shape'] as String);
      if (points.first.lat > 45.02) continue;
      straightCost += cumulativeDistances(points).last / 10000 * 600 * ((l['factor'] as double) - 1);
    }
    final (points, seconds) = straightCost > 720 ? (winding, 720) : (straight, 600);
    return {
      'trip': {
        'summary': {'time': seconds, 'length': 10.0, 'has_toll': false},
        'legs': [
          {'shape': encodePolyline6(points), 'maneuvers': []},
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> request) async => {'edges': []};
}

void main() {
  group('what is pretty', () {
    test('bends, woods, water and villages, each on its own', () {
      expect(pretty(road()), lessThan(0.05));
      expect(pretty(road(amplitude: 60)), greaterThan(0.6));
      final slight = road(amplitude: 12); // no long straight line, few bends
      final alone = pretty(slight);
      expect(pretty(slight, on: grid(cell: woods)), greaterThan(alone + 0.4));
      expect(pretty(slight, on: grid(cell: river)), greaterThan(alone + 0.4));
      // Houses along 1 km out of every 3 km: villages. Everywhere: a town.
      final villages = grid(cellAt: (_, c) => c % 15 < 5 ? houses : 0);
      expect(pretty(slight, on: villages), greaterThan(alone));
      expect(pretty(slight, on: grid(cell: houses)), lessThan(0.05));
      expect(pretty(road(amplitude: 60), on: grid(cell: town | woods)), 0); // suburb
    });

    test('an endless straight line stays dull in a forest, a short one does not count', () {
      expect(pretty(road(), on: grid(cell: woods)), lessThan(0.4));
      expect(pretty(road(km: 0.8), on: grid(cell: woods)), greaterThan(0.7));
      final s = Scenery.of(road(), cumulativeDistances(road()));
      expect(s.between(4000, 6000), closeTo(1 + ScenicTaste.straightExtra, 0.01));
    });

    test('big roads are dull, former nationales lose half', () {
      final r = road(amplitude: 60);
      expect(pretty(r, major: [(0, 20000)]), 0);
      expect(pretty(r, primary: [(0, 20000)]), closeTo(pretty(r) * ScenicTaste.primaryShare, 0.02));
    });

    test('crossings and roundabouts are not bends', () {
      // Right angles every 500 m.
      final stairs = <LatLon>[const LatLon(45, 0)];
      for (var i = 0; i < 10; i++) {
        final p = stairs.last;
        for (var k = 1; k <= 5; k++) {
          stairs.add(i.isEven ? LatLon(p.lat, p.lon + k * 0.00127) : LatLon(p.lat + k * 0.0009, p.lon));
        }
      }
      expect(pretty(stairs), lessThan(0.3));
    });

    test('dull time: a motorway km costs less than a km of straight main road', () {
      RouteResult r(List<(double, double)> motorways) => RouteResult(
          label: 'x', points: road(), travelTimeSeconds: 600, trafficDelaySeconds: 0, lengthMeters: 10000,
          motorwayMeters: motorways.isEmpty ? 0 : 10000, hasToll: false, maneuvers: const [], traffic: const [],
          motorwayRanges: motorways);
      final s = Scenery.of(road(), cumulativeDistances(road()));
      expect(s.dullSeconds(r([(0, 10000)])), lessThan(s.dullSeconds(r([])) * 0.7));
    });
  });

  test('the grid of the app is readable and knows the region', () {
    final g = NatureGrid.parse(File('assets/nature_grid.bin.gz').readAsBytesSync());
    expect(g.natureAt(const LatLon(44.45, -0.75)), greaterThan(0.6)); // Landes forest
    expect(g.natureAt(const LatLon(45.747, -0.631)), greaterThan(0.3)); // Charente at Saintes
    expect(g.townAt(const LatLon(44.838, -0.579)), isTrue); // Bordeaux
    expect(g.townAt(const LatLon(44.857, -0.53)), isTrue); // Cenon
    expect(g.townAt(const LatLon(45.878, -0.679)), isFalse); // Saint-Savinien, a village
    expect(g.builtAt(const LatLon(45.878, -0.679)), greaterThan(0.3));
    expect(g.natureAt(const LatLon(46.12, -0.75)), lessThan(0.5)); // open fields
    expect(g.natureAt(const LatLon(10, 10)), 0); // outside
  });

  group('search', () {
    const from = LatLon(45, 0), to = LatLon(45, 0.127);

    test('the engine is told the dull road and takes the winding one', () async {
      final e = TwoRoads();
      final found = await ScenicFinder(OfflineRouter(e), null).find(from, to, EngineProfile.chill.first, limitSeconds: 900);
      expect(found.routes.first.travelTimeSeconds, 720);
      expect(found.routes.last.travelTimeSeconds, 600);
      expect(found.profiles[found.routes.first]!.dull, isNotEmpty);
      // A wide straight road is worth no more than a small one.
      expect((e.requests.first['costing_options'] as Map)['auto']['top_speed'], ScenicTaste.searches.first.speed);
      final factors = [for (final l in e.requests[1]['linear_cost_factors'] as List) (l as Map)['factor'] as double];
      expect(factors.every((f) => f > 1), isTrue); // Valhalla refuses less than 1
    });

    test('only roads duller than usual are declared', () {
      Map<String, dynamic> ask(double dullness, double usual) => OfflineRouter.buildRouteRequest(from, to,
          EngineProfile.chill.first.withDull([DullLine(road(), dullness)], ScenicTaste.boredom, usual: usual));
      expect(ask(0.6, 0.7)['linear_cost_factors'], isEmpty);
      expect(((ask(1.5, 1)['linear_cost_factors'] as List).single as Map)['factor'], closeTo(3.4 / 2.6, 0.01));
      expect(((ask(1.5, 0)['linear_cost_factors'] as List).single as Map)['factor'], closeTo(3.4, 0.01));
    });

    test('lines that the engine does not recognise never lose the route', () async {
      final e = TwoRoads(refuseLines: true);
      final found = await ScenicFinder(OfflineRouter(e), null).find(from, to, EngineProfile.chill.first, limitSeconds: 900);
      expect(found.routes.single.travelTimeSeconds, 600);
      // Outside the search, the route is computed without them.
      final dull = EngineProfile.chill.first.withDull([DullLine(road(), 1)], 1);
      expect(await OfflineRouter(e).routes(from, to, dull), hasLength(1));
      await expectLater(OfflineRouter(e).routes(from, to, dull, strict: true), throwsA(isA<OfflineUnavailable>()));
    });
  });

  test('polylines survive a round trip', () {
    final p = decodePolyline6(encodePolyline6(road(amplitude: 60)));
    expect(p.length, road().length);
    expect(p.last.lon, closeTo(road().last.lon, 1e-6));
    expect(jsonEncode(p.first.toJson()), contains('45'));
  });
}
