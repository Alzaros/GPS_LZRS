import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/i18n.dart';
import 'package:gps_lzrs/navigation.dart';
import 'package:gps_lzrs/services/reports.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() => L10n.apply('fr'));

  test('language follows the phone unless chosen', () {
    L10n.apply('auto', deviceLanguage: 'fr');
    expect(tr('Bouchon', 'Traffic jam'), 'Bouchon');
    L10n.apply('auto', deviceLanguage: 'de');
    expect(L10n.lang, 'en');
    L10n.apply('fr', deviceLanguage: 'en');
    expect(L10n.lang, 'fr');
    L10n.apply('en');
    expect(trafficLabel('ACCIDENT'), 'Accident');
    expect(trafficLabel('JAM'), 'Traffic jam');
    expect(formatDistance(2500), '2.5 km');
    expect(L10n.tomtomLanguage, 'en-GB');
    L10n.apply('fr');
    expect(formatDistance(2500), '2,5 km');
  });

  ProblemReport sample() => ProblemReport(
    time: DateTime(2026, 12, 10, 18, 5),
    position: const LatLon(44.86, -0.57),
    speedKmh: 32,
    mode: 'fast',
    destination: 'Bassins à flot',
    destinationPosition: const LatLon(44.87, -0.55),
    routeLengthMeters: 2400,
    routeSeconds: 420,
    alongMeters: 900,
    nextInstruction: 'Tournez à droite',
    route: const [LatLon(44.85, -0.58), LatLon(44.86, -0.57), LatLon(44.87, -0.55)],
  );

  test('reports round-trip through storage, newest first', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ReportStore();
    await store.add(sample());
    final second = sample()..note = 'bouchon non signalé';
    final all = await store.add(second);
    expect(all.length, 2);
    final loaded = await store.load();
    expect(loaded.first.note, 'bouchon non signalé');
    expect(loaded.last.destination, 'Bassins à flot');
    expect(loaded.last.route.length, 3);
    expect(loaded.last.position.lat, 44.86);
  });

  test('GeoJSON export has a point and a route per report', () {
    final json = jsonDecode(reportsToGeoJson([sample()])) as Map<String, dynamic>;
    final features = json['features'] as List;
    expect(features.length, 2);
    expect(features[0]['geometry']['type'], 'Point');
    expect(features[0]['properties']['mode'], 'fast');
    expect(features[1]['geometry']['type'], 'LineString');
  });

  test('route simplification keeps both ends', () {
    final pts = [for (var i = 0; i < 1000; i++) LatLon(44 + i / 1000, 0)];
    final s = simplifyRoute(pts, maxPoints: 50);
    expect(s.length, 50);
    expect(s.first, pts.first);
    expect(s.last, pts.last);
  });
}
