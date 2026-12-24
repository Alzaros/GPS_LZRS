import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'geocoding.dart';
import 'secure_key_store.dart';

/// Favourites (home, work...) stored on the phone.
class FavoritesStore {
  static const _key = 'favorites_v1';

  Future<List<Place>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    return [
      for (final e in jsonDecode(raw) as List) Place.fromJson(e as Map<String, dynamic>),
    ];
  }

  Future<void> save(List<Place> favorites) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode([for (final f in favorites) f.toJson()]));
  }
}

/// Last destinations picked from the search, newest first, no duplicates.
class RecentStore {
  static const _key = 'recent_destinations_v1';
  static const maxItems = 10;

  Future<List<Place>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List) Place.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<Place> places) async {
    await (await SharedPreferences.getInstance())
        .setString(_key, jsonEncode([for (final p in places) p.toJson()]));
  }

  /// Puts [place] on top, removing an older copy, and keeps [maxItems].
  Future<List<Place>> add(Place place) async {
    final list = [
      place,
      ...(await load()).where((p) => !samePlace(p, place)),
    ].take(maxItems).toList();
    await _save(list);
    return list;
  }

  Future<List<Place>> remove(Place place) async {
    final list = (await load()).where((p) => !samePlace(p, place)).toList();
    await _save(list);
    return list;
  }

  /// Same name and within about 50 m.
  static bool samePlace(Place a, Place b) =>
      a.name == b.name &&
      (a.position.lat - b.position.lat).abs() < 0.0005 &&
      (a.position.lon - b.position.lon).abs() < 0.0005;
}

/// Persistent settings (small-roads slider, traffic layer).
class SettingsStore {
  static const _secure = SecureKeyStore();

  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  /// Last route mode used (see RouteMode), stored by name.
  Future<String?> routeMode() async => (await _p).getString('route_mode');
  Future<void> setRouteMode(String v) async => (await _p).setString('route_mode', v);

  /// In percent of the fastest route. Earlier versions kept minutes under
  /// another key, which are not reused.
  static const _detourKey = 'detour_percent';

  Future<int> detourPercent(int fallback) async => (await _p).getInt(_detourKey) ?? fallback;
  Future<void> setDetourPercent(int v) async => (await _p).setInt(_detourKey, v);

  /// Map theme: 'auto' (dark between sunset and sunrise), 'light' or 'dark'.
  Future<String> themeMode() async => (await _p).getString('theme_mode') ?? 'auto';
  Future<void> setThemeMode(String v) async => (await _p).setString('theme_mode', v);

  /// Tilted map during a trip (true) or flat.
  Future<bool> map3d() async => (await _p).getBool('map_3d') ?? true;
  Future<void> setMap3d(bool v) async => (await _p).setBool('map_3d', v);

  /// App language: 'auto' (follow the phone), 'fr' or 'en'.
  Future<String> language() async => (await _p).getString('language') ?? 'auto';
  Future<void> setLanguage(String v) async => (await _p).setString('language', v);

  static const _tomtomKey = 'tomtom_key';

  /// The user's own TomTom key, or [fallback] when none was typed.
  ///
  /// It lives in the iPhone Keychain. The preferences only hold it when there
  /// is no Keychain, or when an earlier version of the app put it there: it
  /// is then moved.
  Future<String> tomtomKey(String fallback) async {
    final plain = (await _p).getString(_tomtomKey) ?? '';
    if (plain.isNotEmpty) {
      await setTomtomKey(plain);
      return plain;
    }
    final saved = await _secure.read() ?? '';
    return saved.isEmpty ? fallback : saved;
  }

  Future<void> setTomtomKey(String v) async {
    final secured = await _secure.write(v);
    if (secured || v.isEmpty) {
      await (await _p).remove(_tomtomKey);
    } else {
      await (await _p).setString(_tomtomKey, v);
    }
  }

  Future<bool> trafficLayer() async => (await _p).getBool('traffic_layer') ?? true;
  Future<void> setTrafficLayer(bool v) async => (await _p).setBool('traffic_layer', v);
  Future<bool> dangerLayer() async => (await _p).getBool('danger_layer') ?? true;
  Future<void> setDangerLayer(bool v) async => (await _p).setBool('danger_layer', v);

  /// Whether toll prices are weighed against the time saved.
  Future<bool> tollAware() async => (await _p).getBool('toll_aware') ?? true;
  Future<void> setTollAware(bool v) async => (await _p).setBool('toll_aware', v);
}
