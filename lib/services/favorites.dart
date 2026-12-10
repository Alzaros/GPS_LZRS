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

/// Persistent settings (small-roads slider, traffic layer).
class SettingsStore {
  Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  /// Last route mode used (see RouteMode), stored by name.
  Future<String?> routeMode() async => (await _p).getString('route_mode');
  Future<void> setRouteMode(String v) async => (await _p).setString('route_mode', v);

  Future<int> detourMinutes(int fallback) async => (await _p).getInt('detour_min') ?? fallback;
  Future<void> setDetourMinutes(int v) async => (await _p).setInt('detour_min', v);

  /// Map theme: 'auto' (dark between sunset and sunrise), 'light' or 'dark'.
  Future<String> themeMode() async => (await _p).getString('theme_mode') ?? 'auto';
  Future<void> setThemeMode(String v) async => (await _p).setString('theme_mode', v);

  /// App language: 'auto' (follow the phone), 'fr' or 'en'.
  Future<String> language() async => (await _p).getString('language') ?? 'auto';
  Future<void> setLanguage(String v) async => (await _p).setString('language', v);

  Future<bool> trafficLayer() async => (await _p).getBool('traffic_layer') ?? true;
  Future<void> setTrafficLayer(bool v) async => (await _p).setBool('traffic_layer', v);
}
