import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/offline_download.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/scenic.dart';
import 'package:gps_lzrs/services/tolls.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:valhalla_router/valhalla_router.dart';

const needsKey = String.fromEnvironment('TOMTOM_KEY') == '' ? 'needs --dart-define=TOMTOM_KEY=test' : false;

const from = LatLon(46, 0), to = LatLon(46, 0.1);

Map<String, dynamic> answer() => {
      'trip': {
        'summary': {'time': 600, 'length': 7.7, 'has_toll': false},
        'legs': [
          {
            'shape': encodePolyline6(const [from, LatLon(46, 0.05), to]),
            'maneuvers': <dynamic>[],
          },
        ],
      },
    };

/// The real plugin class, with the iPhone side played by [handler].
class ChannelRouter extends ValhallaRouter {
  @override
  Future<bool> open() async => true;
}

void playEngine(Map<String, dynamic> Function(String method, Map<String, dynamic> request) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('gps_lzrs/valhalla'),
    (call) async => jsonEncode(
        handler(call.method, jsonDecode((call.arguments as Map)['request'] as String) as Map<String, dynamic>)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('errors that the iPhone engine answers as documents', () {
    test('both kinds are exceptions', () async {
      for (final error in [
        {'code': -1, 'message': 'Failed to edge walk'},
        {'error_code': 442, 'error': 'No path could be found'},
      ]) {
        playEngine((_, _) => error);
        await expectLater(ChannelRouter().route({}), throwsA(isA<PlatformException>()));
        await expectLater(ChannelRouter().traceAttributes({}), throwsA(isA<PlatformException>()));
      }
    });

    test('a refused dull line does not lose the route', () async {
      playEngine((method, request) => method == 'route' && !request.containsKey('linear_cost_factors')
          ? answer()
          : {'code': -1, 'message': 'Failed to edge walk'});
      final dull = EngineProfile.chill.first.withDull(const [
        DullLine([from, to], 1),
      ], 1);
      final r = (await OfflineRouter(ChannelRouter()).routes(from, to, dull)).single;
      expect(r.travelTimeSeconds, 600);
      // No attributes: big roads are unknown, not absent.
      expect(r.majorRoadMeters, isNull);
    });
  });

  group('engine answers', () {
    test('the same request is asked once, each caller has its own route', () async {
      var calls = 0;
      playEngine((method, _) {
        if (method != 'route') return {'edges': <dynamic>[]};
        calls++;
        return answer();
      });
      final engine = OfflineRouter(ChannelRouter());
      final all = await Future.wait([
        for (var i = 0; i < 3; i++) engine.routes(from, to, EngineProfile.fastest),
      ]);
      expect(calls, 1);
      all[0].single.toll = const TollCost(5);
      expect(all[1].single.toll, isNull);
      expect((await engine.routes(from, to, EngineProfile.fastest)).single.toll, isNull);
      expect(calls, 1);
      await engine.routes(from, to, EngineProfile.balanced);
      expect(calls, 2);
    });

    test('a failure is asked again', () async {
      var fail = true;
      playEngine((method, _) => method != 'route'
          ? {'edges': <dynamic>[]}
          : fail
              ? {'code': -1, 'message': 'x'}
              : answer());
      final engine = OfflineRouter(ChannelRouter());
      await expectLater(engine.routes(from, to, EngineProfile.fastest), throwsA(isA<OfflineUnavailable>()));
      fail = false;
      expect(await engine.routes(from, to, EngineProfile.fastest), hasLength(1));
    });
  });

  test('before departure, the chosen mode comes first', () async {
    playEngine((method, _) => method == 'route' ? answer() : {'edges': <dynamic>[]});
    final offline = MockClient((_) async => throw http.ClientException('no network'));
    RoutePlan? first;
    final plans = await RoutingService(offline, null, OfflineRouter(ChannelRouter())).planAll(from, to,
        mode: RouteMode.normal,
        maxDetourPercent: 40,
        avoidFor: (_) => const RouteAvoid(),
        onFirst: (p) => first = p);
    expect(plans.keys, RouteMode.values);
    expect(identical(first!.chosen, plans[RouteMode.normal]!.chosen), isTrue);
  });

  test('off the route in a dead zone: one failed request, not one after the other', () async {
    playEngine((method, _) => method == 'route' ? answer() : {'edges': <dynamic>[]});
    var requests = 0;
    MockClient dead() => MockClient((_) async {
          requests++;
          throw http.ClientException('no network');
        });
    Future<RoutePlan> plan({required bool urgent}) {
      requests = 0;
      return RoutingService(dead(), null, OfflineRouter(ChannelRouter()))
          .plan(from, to, mode: RouteMode.chill, maxDetourPercent: 40, urgent: urgent);
    }

    expect((await plan(urgent: true)).chosen.ownEngine, isTrue);
    expect(requests, 1);
    expect((await plan(urgent: false)).chosen.ownEngine, isTrue);
    expect(requests, greaterThan(1)); // before departure, TomTom gets every chance
  }, skip: needsKey);

  group('offline map', () {
    final region = OfflineRegionDefinition(
      bounds: LatLngBounds(southwest: const LatLng(45, -1), northeast: const LatLng(46, 0)),
      mapStyleUrl: 'https://example.com/style',
      minZoom: 5,
      maxZoom: 6,
    );
    late void Function(DownloadRegionStatus) send;
    Future<OfflineRegion> start(OfflineRegionDefinition d,
        {Map<String, dynamic> metadata = const {}, dynamic Function(DownloadRegionStatus)? onEvent}) async {
      send = onEvent!;
      return OfflineRegion(id: 1, definition: d, metadata: metadata);
    }

    test('done when the tiles are there, not when the region is created', () async {
      var done = false;
      final download = downloadWholeRegion(region, name: 'x', start: start).then((_) => done = true);
      await pumpEventQueue();
      expect(done, isFalse);
      send(InProgress(100)); // the first tile known, not the last
      await pumpEventQueue();
      expect(done, isFalse);
      send(Success());
      await download;
      expect(done, isTrue);
    });

    test('without news it ends, as a failure when tiles are missing', () async {
      Future<void> run() =>
          downloadWholeRegion(region, name: 'x', start: start, stalled: const Duration(milliseconds: 30));
      final cut = run();
      send(InProgress(40));
      await expectLater(cut, throwsA(isA<TimeoutException>()));
      final whole = run();
      send(InProgress(100));
      await whole;
    });
  });

  test('new roads: the quick search agrees with the whole one', () {
    RouteResult route(double Function(int) lat) {
      final points = [for (var i = 0; i <= 1000; i++) LatLon(lat(i), i * 0.0005)];
      return RouteResult(
          label: 'x', points: points, travelTimeSeconds: 1, trafficDelaySeconds: 0,
          lengthMeters: cumulativeDistances(points).last, motorwayMeters: 0, hasToll: false,
          maneuvers: const [], traffic: const []);
    }

    final straight = route((_) => 46);
    // Leaves the road from 40 % to 60 %, then comes back to it.
    final detour = route((i) => i > 400 && i < 600 ? 46 + 0.01 * math.sin((i - 400) / 200 * math.pi) : 46);
    expect(newRoadMeters(straight, straight), 0);
    expect(newRoadMeters(straight, detour) / detour.lengthMeters, closeTo(0.2, 0.02));
  });
}
