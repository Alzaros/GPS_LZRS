import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/favorites.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/tolls.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:valhalla_router/valhalla_router.dart';

import 'live_reroute_test.dart' show line, needsKey;
import 'offline_routing_test.dart' show encodePolyline6;

/// A trip of [minutes] with a toll, on its own road unless [lat] is 46.
RouteResult trip(int minutes, {double toll = 0, double lat = 46.02, int delay = 0}) =>
    line(lat: lat, seconds: minutes * 60, delay: delay)..toll = TollCost(toll);

/// Straight toll motorway (fast) or free road 0.02° north (slower), whole or
/// from the excluded places on.
class TollEngine extends ValhallaRouter {
  final double freeKmh;
  TollEngine({this.freeKmh = 100});
  @override
  Future<bool> open() async => true;

  @override
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) async {
    final l = (request['locations'] as List).cast<Map>();
    final auto = (request['costing_options'] as Map)['auto'] as Map;
    final a = LatLon(l[0]['lat'] as double, l[0]['lon'] as double);
    final b = LatLon(l[1]['lat'] as double, l[1]['lon'] as double);
    final blocked = [for (final p in (request['exclude_locations'] as List? ?? const [])) (p as Map)['lon'] as double];
    bool free(double lon) =>
        auto['exclude_tolls'] == true || blocked.any((x) => (x - lon).abs() < 0.03);
    final pts = <LatLon>[];
    var hours = 0.0;
    for (var i = 0; i <= 400; i++) {
      final lon = a.lon + (b.lon - a.lon) * i / 400;
      pts.add(LatLon(46 + (i > 0 && i < 400 && free(lon) ? 0.02 : 0), lon));
      if (i > 0) hours += distanceMeters(pts[i - 1], pts[i]) / 1000 / (free(lon) ? freeKmh : 130);
    }
    return {
      'trip': {
        'summary': {'time': hours * 3600, 'length': cumulativeDistances(pts).last / 1000, 'has_toll': pts[200].lat == 46},
        'legs': [
          {
            'shape': encodePolyline6(pts),
            'maneuvers': [
              {'type': 1, 'begin_shape_index': 0, 'instruction': 'Départ'},
              {'type': 4, 'begin_shape_index': 400, 'instruction': 'Arrivée'},
            ],
          },
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> request) async {
    final p = decodePolyline6(request['encoded_polyline'] as String);
    return {
      'edges': [
        for (var i = 1; i < p.length; i++)
          {
            'road_class': p[i].lat > 46.01 ? 'primary' : 'motorway',
            'toll': p[i].lat < 46.01 && p[i - 1].lat < 46.01,
            'begin_shape_index': i - 1,
            'end_shape_index': i,
          },
      ],
    };
  }
}

void main() {
  group('offers while driving', () {
    bool offer(RouteResult current, RouteResult other, {int tripMinutes = 60, bool aware = true}) =>
        worthOffering(current, other, tripSeconds: tripMinutes * 60, tollAware: aware);

    test('the gain must be 5 % of the trip, 2 minutes at least', () {
      expect(gainThreshold(35 * 60), 120);
      expect(gainThreshold(120 * 60), 360);
      expect(offer(trip(60, lat: 46), trip(55), tripMinutes: 120), isFalse);
      expect(offer(trip(60, lat: 46), trip(54), tripMinutes: 120), isTrue);
    });

    test('4 EUR more must save 8 minutes', () {
      expect(offer(trip(60, lat: 46), trip(58, toll: 4)), isFalse);
      expect(offer(trip(60, lat: 46), trip(53, toll: 4)), isFalse);
      expect(offer(trip(60, lat: 46), trip(52, toll: 4)), isTrue);
    });

    test('4 EUR less for 2 minutes more is offered', () {
      expect(offer(trip(60, lat: 46, toll: 4), trip(62)), isTrue);
      expect(offer(trip(60, lat: 46, toll: 4), trip(67)), isFalse);
    });

    test('never more than 15 % of the trip lost to save a toll', () {
      expect(offer(trip(60, lat: 46, toll: 30), trip(69)), isTrue);
      expect(offer(trip(60, lat: 46, toll: 30), trip(70)), isFalse);
      final quick = trip(117, toll: 31), free = trip(166), cheaper = trip(130, toll: 20);
      expect(withinTollLoss([free, quick, cheaper]), [quick, cheaper]);
    });

    test('with the setting off, only time counts', () {
      expect(offer(trip(60, lat: 46), trip(56, toll: 40), aware: false), isTrue);
      expect(offer(trip(60, lat: 46, toll: 4), trip(62), aware: false), isFalse);
    });

    test('only small changes, unless the road is closed', () {
      RouteResult long(double lat, int minutes, [String kind = 'JAM']) {
        final r = line(lat: lat, toLon: 1.3, seconds: minutes * 60);
        return RouteResult(
            label: '', points: r.points, travelTimeSeconds: r.travelTimeSeconds, trafficDelaySeconds: 0,
            lengthMeters: r.lengthMeters, motorwayMeters: 0, hasToll: false, maneuvers: const [],
            traffic: [TrafficSection(5000, 0, kind, 6000)]);
      }

      RouteResult? pick(RouteResult current, RouteResult other) =>
          pickOffer(current, [other], tripSeconds: 3600, tollAware: true);
      expect(pick(long(46, 70), long(46.05, 50)), isNull);
      expect(pick(long(46, 70, 'ROAD_CLOSURE'), long(46.05, 50)), isNotNull);
      // Same trip with 10 km of other roads.
      final base = long(46, 70);
      final pts = [for (final p in base.points) p.lon > 0.5 && p.lon < 0.62 ? LatLon(46.01, p.lon) : p];
      final detour = RouteResult(
          label: '', points: pts, travelTimeSeconds: 3600, trafficDelaySeconds: 0,
          lengthMeters: cumulativeDistances(pts).last, motorwayMeters: 0, hasToll: false,
          maneuvers: const [], traffic: const []);
      expect(pick(base, detour), same(detour));
    });
  });

  group('toll price of a route', () {
    RouteResult toll(List<LatLon> pts, [List<(double, double)>? ranges]) => RouteResult(
        label: '', points: pts, travelTimeSeconds: 3600, trafficDelaySeconds: 0,
        lengthMeters: cumulativeDistances(pts).last, motorwayMeters: 0, hasToll: true,
        maneuvers: const [], traffic: const [], tollRanges: ranges ?? [(0, cumulativeDistances(pts).last)]);
    final nets = [
      for (final n in (jsonDecode(File('assets/tolls/asf_class1.json').readAsStringSync()) as Map)['networks'] as List)
        TollNetwork.fromJson(n as Map<String, dynamic>),
    ];
    final a10 = nets.firstWhere((n) => n.id == 'a10-a83-a837-a87');
    List<LatLon> through(List<String> names) {
      final at = [for (final n in names) a10.stations.firstWhere((s) => s?.name == n)!.position];
      return [
        for (var i = 0; i + 1 < at.length; i++)
          for (var t = 0; t < 20; t++)
            LatLon(at[i].lat + (at[i + 1].lat - at[i].lat) * t / 20, at[i].lon + (at[i + 1].lon - at[i].lon) * t / 20),
        at.last,
      ];
    }

    test('official price between the stations driven through', () {
      final c = TollSaverService.costOf(
          nets, toll(through(['Saintes', 'Pons', 'Mirambeau', 'St-Aubin-de-Blaye', 'Péage de Virsac'])));
      expect(c.euros, 11.90);
      expect(c.estimated, isFalse);
    });

    test('unknown operator: estimated per km', () {
      final r = line(lat: 48, toLon: 1.35); // about 100 km, no station
      final c = TollSaverService.costOf(nets, toll(r.points));
      expect(c.euros, closeTo(r.lengthMeters / 1000 * 0.12, 0.01));
      expect(c.estimated, isTrue);
    });

    test('free route costs nothing', () async {
      final r = line();
      await TollSaverService(nets).price(r);
      expect(r.toll!.euros, 0);
      expect(r.toll!.estimated, isFalse);
    });
  });

  group('Rapide with tolls', () {
    const from = LatLon(46, 0), to = LatLon(46, 1.3); // ~100 km, 12 EUR estimated
    Future<RoutePlan> plan(double freeKmh, bool aware) => RoutingService(
            MockClient((_) async => http.Response('', 503)), null, OfflineRouter(TollEngine(freeKmh: freeKmh)), null,
            TollSaverService(const []))
        .plan(from, to, mode: RouteMode.fast, maxDetourMinutes: 0, alternatives: true, tollAware: aware);

    test('takes the free road when the toll is not worth it', () async {
      final p = await plan(122, true); // about 6 min for 12 EUR
      expect(p.chosen.toll!.euros, 0);
      // The quick one stays a choice, and the reference.
      expect(p.options.any((r) => r.toll!.euros > 11), isTrue);
      expect(p.extraSeconds, greaterThan(240));
    });

    test('keeps the motorway when it saves enough, or when tolls are ignored', () async {
      expect((await plan(60, true)).chosen.toll!.euros, greaterThan(11)); // 55 min
      expect((await plan(122, false)).chosen.toll!.euros, greaterThan(11));
    });

    test('a free road 24 % longer is not taken, even for a dear toll', () async {
      const far = LatLon(46, 3.2); // ~247 km, 30 EUR: worth 60 min
      final p = await RoutingService(MockClient((_) async => http.Response('', 503)), null,
              OfflineRouter(TollEngine(freeKmh: 105)), null, TollSaverService(const []))
          .plan(from, far, mode: RouteMode.fast, maxDetourMinutes: 0, alternatives: true, tollAware: true);
      expect(p.extraSeconds, lessThanOrEqualTo(maxTollLoss(p.fastest.travelTimeSeconds)));
      expect(p.chosen.toll!.euros, greaterThan(1));
    });

    test('a quicker Normal does not replace a cheaper Rapide', () {
      RoutePlan one(RouteResult r) => RoutePlan(r, r);
      final cheap = trip(62), quick = trip(60, toll: 4);
      expect(neverSlowerThan(one(cheap), one(quick), tollAware: true).chosen, same(cheap));
      expect(neverSlowerThan(one(cheap), one(quick)).chosen, same(quick));
    });
  });

  test('a jam is cut out of the current trip, the rest is unchanged', () async {
    // The jam sits at 0.65° east on the motorway; roads 0.02° north are free.
    final client = MockClient((req) async {
      final points = (jsonDecode(req.body) as Map)['supportingPoints'] as List;
      final pts = [for (final p in points.cast<Map>()) LatLon(p['latitude'] as double, p['longitude'] as double)];
      final jam = pts.indexWhere((p) => p.lon > 0.64 && p.lon < 0.66 && p.lat < 46.01);
      final end = pts.lastIndexWhere((p) => p.lon < 0.66);
      return http.Response(
          jsonEncode({
            'routes': [
              {
                'summary': {
                  'lengthInMeters': cumulativeDistances(pts).last,
                  'travelTimeInSeconds': jam < 0 ? 3100 : 4500,
                  'trafficDelayInSeconds': jam < 0 ? 0 : 1500,
                },
                'legs': [
                  {'points': points},
                ],
                'sections': [
                  if (jam >= 0)
                    {'sectionType': 'TRAFFIC', 'startPointIndex': jam, 'endPointIndex': end,
                     'delayInSeconds': 1500, 'simpleCategory': 'JAM'},
                ],
              },
            ],
          }),
          200);
    });
    final service = RoutingService(client, null, OfflineRouter(TollEngine()), null, TollSaverService(const []));
    final current = (await service.refresh(line(toLon: 1.3), 0))!;
    expect(current.trafficDelaySeconds, 1500);
    final r = (await service.localDetour(current, RouteMode.fast, tollAware: true))!;
    expect(r.trafficDelaySeconds, 0);
    expect(newRoadMeters(current, r), inExclusiveRange(1000, 20000));
    expect(pickOffer(current, [r], tripSeconds: 3600, tollAware: true), same(r));
    // Nothing to do without a jam.
    expect(await service.localDetour(r, RouteMode.fast, tollAware: true), isNull);
  }, skip: needsKey);

  test('tolls count by default, and the choice is remembered', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore();
    expect(await store.tollAware(), isTrue);
    await store.setTollAware(false);
    expect(await store.tollAware(), isFalse);
  });
}
