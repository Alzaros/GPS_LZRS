import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'geocoding.dart';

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
  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  /// Last route mode used (see RouteMode), stored by name.
  Future<String?> routeMode() async => (await _p).getString('route_mode');
  Future<void> setRouteMode(String v) async => (await _p).setString('route_mode', v);

  /// v2: the detour is now measured against the real fastest route (motorway
  /// included), so a value chosen for the old meaning is not reused.
  static const _detourKey = 'detour_min_v2';

  Future<int> detourMinutes(int fallback) async => (await _p).getInt(_detourKey) ?? fallback;
  Future<void> setDetourMinutes(int v) async => (await _p).setInt(_detourKey, v);

  /// Map theme: 'auto' (dark between sunset and sunrise), 'light' or 'dark'.
  Future<String> themeMode() async => (await _p).getString('theme_mode') ?? 'auto';
  Future<void> setThemeMode(String v) async => (await _p).setString('theme_mode', v);

  /// Tilted map during a trip (true) or flat.
  Future<bool> map3d() async => (await _p).getBool('map_3d') ?? true;
  Future<void> setMap3d(bool v) async => (await _p).setBool('map_3d', v);

  /// App language: 'auto' (follow the phone), 'fr' or 'en'.
  Future<String> language() async => (await _p).getString('language') ?? 'auto';
  Future<void> setLanguage(String v) async => (await _p).setString('language', v);

  /// The user's own TomTom key, or [fallback] when none was typed.
  Future<String> tomtomKey(String fallback) async {
    final saved = (await _p).getString('tomtom_key') ?? '';
    return saved.isEmpty ? fallback : saved;
  }

  Future<void> setTomtomKey(String v) async =>
      v.isEmpty ? (await _p).remove('tomtom_key') : (await _p).setString('tomtom_key', v);

  Future<bool> trafficLayer() async => (await _p).getBool('traffic_layer') ?? true;
  Future<void> setTrafficLayer(bool v) async => (await _p).setBool('traffic_layer', v);
  Future<bool> dangerLayer() async => (await _p).getBool('danger_layer') ?? true;
  Future<void> setDangerLayer(bool v) async => (await _p).setBool('danger_layer', v);

  /// Whether toll prices are weighed against the time saved.
  Future<bool> tollAware() async => (await _p).getBool('toll_aware') ?? true;
  Future<void> setTollAware(bool v) async => (await _p).setBool('toll_aware', v);
}
