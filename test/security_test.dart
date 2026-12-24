import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/config.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/danger_zones.dart';
import 'package:gps_lzrs/services/favorites.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/safe_error.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const secret = 'S3cretTomTomKey';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the TomTom key never reaches the screen', () {
    setUp(() {
      final before = Config.tomtomKey;
      Config.tomtomKey = secret;
      addTearDown(() => Config.tomtomKey = before);
    });

    // What package:http throws without network: the address is in the text.
    final offline = MockClient((req) async => throw http.ClientException('Failed host lookup', req.url));

    test('route without network', () async {
      Object? error;
      try {
        await RoutingService(offline).plan(const LatLon(46.32, -0.46), const LatLon(44.84, -0.58),
            mode: RouteMode.normal, maxDetourPercent: 40);
      } catch (e) {
        error = e;
      }
      expect('$error', contains(secret), reason: 'the raw error is what must not be shown');
      expect(safeError(error!), isNot(contains(secret)));
      expect(safeError(error), isNot(contains('46.32')));
    });

    test('search without network', () async {
      await expectLater(
        GeocodingService(offline).search('3 rue de la paix'),
        throwsA(predicate((e) => !'$e'.contains(secret) && !'$e'.contains('uri='))),
      );
    });

    test('messages of our own are kept, keys are removed', () {
      expect(safeError(RoutingException('Aucun trajet trouvé.')), 'Aucun trajet trouvé.');
      expect(safeError(http.ClientException('HTTP 403')), 'HTTP 403');
      expect(safeError(TimeoutException('x')), isNot(contains('TimeoutException')));
      expect(redactKey('https://a.b/c?key=other&x=1 $secret'), 'https://a.b/c?key=***&x=1 ***');
    });
  });

  group('key storage on iPhone', () {
    const channel = MethodChannel('gps_lzrs/secure_key');
    String? keychain;
    var works = true;

    setUp(() {
      keychain = null;
      works = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'read') return keychain;
        if (works) keychain = call.arguments as String;
        return works;
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test('a key saved by an earlier version moves to the Keychain', () async {
      SharedPreferences.setMockInitialValues({'tomtom_key': 'old'});
      expect(await SettingsStore().tomtomKey(''), 'old');
      expect(keychain, 'old');
      expect((await SharedPreferences.getInstance()).getString('tomtom_key'), isNull);
      expect(await SettingsStore().tomtomKey(''), 'old');
    });

    test('the key is not lost when the Keychain is refused', () async {
      works = false;
      SharedPreferences.setMockInitialValues({'tomtom_key': 'old'});
      expect(await SettingsStore().tomtomKey(''), 'old');
      expect(await SettingsStore().tomtomKey(''), 'old');
    });
  });

  test('the camera list is never downloaded unencrypted', () async {
    SharedPreferences.setMockInitialValues({});
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      return http.Response(
          jsonEncode({
            'resources': [
              {'format': 'csv', 'last_modified': '2026', 'url': 'http://example.org/radars.csv'},
            ],
          }),
          200);
    });
    final route = RouteResult(
      label: 'test',
      points: const [LatLon(46.32, -0.46), LatLon(46.33, -0.46)],
      travelTimeSeconds: 60,
      trafficDelaySeconds: 0,
      lengthMeters: 1100,
      motorwayMeters: 0,
      hasToll: false,
      maneuvers: const [],
      traffic: const [],
    );
    expect(await DangerZoneService(client).zonesFor(route), isEmpty);
    expect(seen.map((u) => u.scheme), everyElement('https'));
  });
}
