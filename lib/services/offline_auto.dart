import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../geo.dart';
import 'geocoding.dart';
import 'offline_download.dart';

/// Downloads the map around favourites automatically, on Wi-Fi only, so the
/// usual trips still show a map without mobile data.
///
/// Regions: around "home" (about 20 km, zoom 5 to 14) and, for each other
/// favourite, the box covering home and that favourite (zoom 5 to 13).
/// A region is refreshed at most every 30 days.
class OfflineAutoService {
  static const _doneKey = 'offline_auto_done_v1';
  static const _refreshEvery = Duration(days: 30);

  bool _running = false;

  Future<bool> _onWifi() async => (await Connectivity().checkConnectivity())
      .contains(ConnectivityResult.wifi);

  Stream<bool> get wifiChanges => Connectivity().onConnectivityChanged
      .map((r) => r.contains(ConnectivityResult.wifi))
      .distinct();

  Future<void> run(List<Place> favorites, {Place? home}) async {
    if (_running || favorites.isEmpty) return;
    _running = true;
    try {
      if (!await _onWifi()) return;
      final prefs = await SharedPreferences.getInstance();
      final done = Map<String, String>.from(
        (prefs.getStringList(_doneKey) ?? const []).fold<Map<String, String>>(
          {},
          (m, e) {
            final i = e.indexOf('=');
            if (i > 0) m[e.substring(0, i)] = e.substring(i + 1);
            return m;
          },
        ),
      );

      final regions = <(String, LatLngBounds, double)>[];
      if (home != null) {
        regions.add((
          _key('home', [home.position]),
          _box([home.position], pad: 0.2),
          14,
        ));
      }
      for (final f in favorites) {
        if (home != null && f.position.toString() == home.position.toString()) {
          continue;
        }
        final pts = [f.position, if (home != null) home.position];
        regions.add((
          _key(f.name, pts),
          _box(pts, pad: home == null ? 0.2 : 0.1),
          13,
        ));
      }

      for (final (key, bounds, maxZoom) in regions) {
        final last = DateTime.tryParse(done[key] ?? '');
        if (last != null && DateTime.now().difference(last) < _refreshEvery) {
          continue;
        }
        if (!await _onWifi()) return; // stop as soon as Wi-Fi is lost
        await setOfflineTileCountLimit(100000);
        for (final style in [Config.styleDay, Config.styleNight]) {
          await downloadWholeRegion(
            OfflineRegionDefinition(
              bounds: bounds,
              mapStyleUrl: style,
              minZoom: 5,
              maxZoom: maxZoom,
            ),
            name: 'auto:$key',
          );
        }
        done[key] = DateTime.now().toIso8601String();
        await prefs.setStringList(_doneKey, [
          for (final e in done.entries) '${e.key}=${e.value}',
        ]);
      }
    } catch (_) {
      // best effort: try again on the next launch or Wi-Fi connection
    } finally {
      _running = false;
    }
  }

  static String _key(String name, List<LatLon> pts) =>
      '$name@${pts.map((p) => '${p.lat.toStringAsFixed(2)},${p.lon.toStringAsFixed(2)}').join('|')}';

  static LatLngBounds _box(List<LatLon> pts, {required double pad}) {
    var s = 90.0, n = -90.0, w = 180.0, e = -180.0;
    for (final p in pts) {
      s = math.min(s, p.lat);
      n = math.max(n, p.lat);
      w = math.min(w, p.lon);
      e = math.max(e, p.lon);
    }
    return LatLngBounds(
      southwest: LatLng(s - pad, w - pad),
      northeast: LatLng(n + pad, e + pad),
    );
  }
}
