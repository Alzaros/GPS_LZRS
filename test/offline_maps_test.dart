import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/i18n.dart';
import 'package:gps_lzrs/offline_maps_tile.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/offline_auto.dart';
import 'package:gps_lzrs/services/offline_maps.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _area = OfflineRegionDefinition(
  bounds: LatLngBounds(southwest: const LatLng(45, -1), northeast: const LatLng(46, 0)),
  mapStyleUrl: 'x',
  minZoom: 5,
  maxZoom: 14,
);

class FakeMaps extends OfflineMaps {
  final stored = <int, Map<String, dynamic>>{};
  final downloads = <String>[];
  final undeletable = <int>{};
  Future<void> Function()? duringDownload;
  var _id = 0;

  void add(String name, {DateTime? saved}) =>
      stored[_id++] = {'name': name, if (saved != null) 'saved': saved.toIso8601String()};

  Set<String> get names => {for (final m in stored.values) m['name'] as String};

  @override
  Future<List<OfflineRegion>> regions() async =>
      [for (final e in stored.entries) OfflineRegion(id: e.key, definition: _area, metadata: e.value)];

  @override
  Future<void> delete(int id) async {
    if (undeletable.contains(id)) throw StateError('locked');
    stored.remove(id);
  }

  @override
  Future<void> setMetadata(int id, Map<String, dynamic> metadata) async => stored[id] = metadata;

  @override
  Future<void> reset() async => stored.clear();

  @override
  Future<String?> databasePath() async => null;

  @override
  Future<void> download(OfflineRegionDefinition definition,
      {required String name, void Function(double percent)? onProgress}) async {
    downloads.add(name);
    final during = duringDownload;
    duringDownload = null;
    await during?.call();
    stored.removeWhere((_, m) => m['name'] == name);
    add(name, saved: DateTime.now());
  }
}

class TestAuto extends OfflineAutoService {
  bool wifi = true;
  TestAuto(FakeMaps maps) : super(maps: maps);

  @override
  Future<bool> onWifi() async => wifi;
}

void main() {
  const home = Place('Maison', '', LatLon(46.32, -0.46));
  const newHome = Place('Maison', '', LatLon(44.84, -0.58));
  const work = Place('Boulot', '', LatLon(46.16, -1.15));
  late FakeMaps maps;
  late TestAuto auto;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    maps = FakeMaps();
    auto = TestAuto(maps);
  });

  group('trip maps', () {
    final now = DateTime(2027, 1, 31, 12);

    test('are deleted after 30 days, favourite maps are not', () async {
      maps
        ..add('Royan', saved: now.subtract(const Duration(days: 30)))
        ..add('Niort', saved: now.subtract(const Duration(days: 29)))
        ..add('auto:home@1,1', saved: now.subtract(const Duration(days: 90)));
      await maps.deleteOldTrips(now: now);
      expect(maps.names, {'Niort', 'auto:home@1,1'});
    });

    test('without a date start their 30 days now', () async {
      maps.add('Royan');
      await maps.deleteOldTrips(now: now);
      expect(maps.names, {'Royan'});
      await maps.deleteOldTrips(now: now.add(const Duration(days: 30)));
      expect(maps.names, isEmpty);
    });

    test('one that cannot be deleted does not keep the others', () async {
      final old = now.subtract(const Duration(days: 40));
      maps
        ..add('A', saved: old)
        ..add('B', saved: old)
        ..undeletable.add(0);
      await maps.deleteOldTrips(now: now);
      expect(maps.names, {'A'});
    });

    test('are cleaned even without favourites or Wi-Fi', () async {
      auto.wifi = false;
      maps.add('Royan', saved: DateTime.now().subtract(const Duration(days: 31)));
      await auto.run(const []);
      expect(maps.names, isEmpty);
    });
  });

  group('favourite maps', () {
    test('are downloaded once, and again after an erase', () async {
      await auto.run(const [home, work], home: home);
      expect(maps.downloads, hasLength(2));
      await auto.run(const [home, work], home: home);
      expect(maps.downloads, hasLength(2));
      await maps.clear();
      await auto.run(const [home, work], home: home);
      expect(maps.downloads, hasLength(4));
    });

    test('go with their favourite, even without Wi-Fi, and trips stay', () async {
      await auto.run(const [home, work], home: home);
      maps.add('Royan', saved: DateTime.now());
      auto.wifi = false;
      await auto.run(const [home], home: home);
      expect(maps.names, hasLength(2));
      expect(maps.names.any((n) => n.contains('Boulot')), isFalse);
      expect(maps.names, contains('Royan'));
      // Added again: downloaded again.
      auto.wifi = true;
      await auto.run(const [home, work], home: home);
      expect(maps.names.any((n) => n.contains('Boulot')), isTrue);
    });

    test('of the old home stay until the new ones are there', () async {
      await auto.run(const [home, work], home: home);
      final before = maps.names;
      auto.wifi = false;
      await auto.run(const [newHome, work], home: newHome);
      expect(maps.names, before);
      auto.wifi = true;
      await auto.run(const [newHome, work], home: newHome);
      expect(maps.names, hasLength(2));
      expect(maps.names.intersection(before), isEmpty);
    });

    test('a favourite removed during its download leaves no map', () async {
      maps.duringDownload = () => auto.run(const [home], home: home);
      await auto.run(const [work, home], home: home);
      expect(maps.names, hasLength(1));
      expect(maps.names.single, startsWith('auto:home@'));
    });
  });

  test('size in words', () {
    L10n.apply('fr');
    expect(sizeText(0), '0 Mo');
    expect(sizeText(200000), 'moins de 1 Mo');
    expect(sizeText(145400000), '145 Mo');
    expect(sizeText(1240000000), '1,2 Go');
  });

  testWidgets('settings: erase asks first, then shows what is left', (tester) async {
    L10n.apply('fr');
    maps
      ..add('Royan')
      ..add('Niort');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: OfflineMapsTile(maps: maps))));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 cartes enregistrées'), findsOneWidget);

    await tester.tap(find.text('Tout effacer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(maps.stored, hasLength(2));

    await tester.tap(find.text('Tout effacer'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Tout effacer'));
    await tester.pumpAndSettle();
    expect(maps.stored, isEmpty);
    expect(find.textContaining('Aucune carte enregistrée'), findsOneWidget);
  });
}
