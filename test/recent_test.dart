import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/favorites.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('recent destinations: newest first, no duplicates, max 10', () async {
    SharedPreferences.setMockInitialValues({});
    final store = RecentStore();
    for (var i = 0; i < 12; i++) {
      await store.add(Place('P$i', '', LatLon(44 + i / 100, -0.5)));
    }
    var list = await store.add(const Place('P5', '', LatLon(44.05, -0.5)));
    expect(list.length, 10);
    expect(list.first.name, 'P5');
    expect(list.where((p) => p.name == 'P5').length, 1);
    expect(list.any((p) => p.name == 'P0'), isFalse);
    list = await store.remove(list.first);
    expect(list.first.name, 'P11');
    expect((await store.load()).length, 9);
  });
}
