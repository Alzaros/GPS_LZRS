import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../geo.dart';
import 'geocoding.dart';
import 'offline_maps.dart';

/// Downloads the map around favourites automatically, on Wi-Fi only, so the
/// usual trips still show a map without mobile data.
///
/// Regions: around "home" (about 20 km, zoom 5 to 14) and, for each other
/// favourite, the box covering home and that favourite (zoom 5 to 13).
/// A region is refreshed at most every 30 days, and deleted once its favourite
/// is gone. Old trip maps are deleted on the same occasions.
class OfflineAutoService {
  OfflineAutoService({OfflineMaps? maps}) : _maps = maps ?? OfflineMaps();

  final OfflineMaps _maps;
  static const _doneKey = 'offline_auto_done_v1';
  static const _refreshEvery = Duration(days: 30);

  bool _running = false;
  (List<Place>, Place?)? _next;

  /// Replaced in tests.
  Future<bool> onWifi() async => (await Connectivity().checkConnectivity())
      .contains(ConnectivityResult.wifi);

  Stream<bool> get wifiChanges => Connectivity().onConnectivityChanged
      .map((r) => r.contains(ConnectivityResult.wifi))
      .distinct();

  /// Call it again whenever the favourites change: a call made during a
  /// download is taken into account at its end.
  Future<void> run(List<Place> favorites, {Place? home}) async {
    _next = (favorites, home);
    if (_running) return;
    _running = true;
    try {
      while (_next != null) {
        final (favs, h) = _next!;
        _next = null;
        await _run(favs, h);
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _run(List<Place> favorites, Place? home) async {
    try {
      await _maps.deleteOldTrips();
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

      // A removed favourite: its map goes now, even without Wi-Fi.
      final names = {for (final (key, _, _) in regions) _nameIn(key)};
      await _maps.deleteAuto((key) => !names.contains(_nameIn(key)));

      final saved = {
        for (final r in await _maps.regions())
          if (OfflineMaps.isAuto(r)) OfflineMaps.nameOf(r),
      };
      for (final (key, bounds, maxZoom) in regions) {
        final name = '${OfflineMaps.autoPrefix}$key';
        final last = DateTime.tryParse(done[key] ?? '');
        // The date alone is not enough: the maps can be erased in the settings.
        if (last != null && saved.contains(name) && DateTime.now().difference(last) < _refreshEvery) {
          continue;
        }
        if (_next != null) return; // the favourites changed meanwhile
        if (!await onWifi()) return; // stop as soon as Wi-Fi is lost
        await _maps.download(
          OfflineRegionDefinition(
            bounds: bounds,
            mapStyleUrl: Config.offlineStyle,
            minZoom: 5,
            maxZoom: maxZoom,
          ),
          name: name,
        );
        done[key] = DateTime.now().toIso8601String();
        await prefs.setStringList(_doneKey, [
          for (final e in done.entries) '${e.key}=${e.value}',
        ]);
      }

      // A favourite that moved, or a new home: the old map stayed until the
      // new ones were all there.
      final wanted = {for (final (key, _, _) in regions) key};
      await _maps.deleteAuto((key) => !wanted.contains(key));
    } catch (_) {
      // best effort: try again on the next launch or Wi-Fi connection
    }
  }

  static String _nameIn(String key) {
    final at = key.lastIndexOf('@');
    return at < 0 ? key : key.substring(0, at);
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
