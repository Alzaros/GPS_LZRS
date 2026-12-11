import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../geo.dart';
import 'routing.dart';

/// A legal "zone de danger" on the route, in meters from the route start.
///
/// French law forbids telling drivers where a speed camera is exactly. Like
/// commercial apps, we only announce a zone (300 m in town, 2 km on other
/// roads, 4 km on motorways) and the camera can be anywhere inside it. The
/// camera position is never shown or announced.
class DangerZone {
  final double startMeters;
  final double endMeters;
  const DangerZone(this.startMeters, this.endMeters);
  double get lengthMeters => endMeters - startMeters;
}

/// A fixed camera from the official list and how far from the route line it
/// may be and still be on that road. The list gives some cameras with only
/// 2 or 3 decimals (up to ~500 m off); with a fixed 40 m tolerance those
/// were silently dropped, which is why some zones were never announced.
class Camera {
  final LatLon position;
  final double toleranceMeters;
  const Camera(this.position, [this.toleranceMeters = DangerZoneService.baseTolerance]);
}

/// Loads the official fixed speed camera list (Ministère de l'Intérieur,
/// data.gouv.fr, Licence Ouverte) and turns it into danger zones on a route.
class DangerZoneService {
  static const _datasetApi = 'https://www.data.gouv.fr/api/1/datasets/liste-des-radars-fixes-en-france/';
  static const _cacheKey = 'radar_points_v2';
  static const _cacheDateKey = 'radar_points_date_v2';

  /// Distance between a precisely placed camera and the route line that
  /// still counts as "on the route": camera on the other carriageway,
  /// route drawn on the road axis.
  static const baseTolerance = 50.0;

  /// Most a badly placed camera is allowed to be from the route.
  static const maxTolerance = 200.0;

  /// The danger zone is announced this far before it starts.
  static const announceMeters = 500.0;
  static const _refreshEvery = Duration(days: 7);

  final http.Client _client;
  DangerZoneService([http.Client? client]) : _client = client ?? http.Client();

  List<Camera>? _points;

  Future<List<Camera>> _load() async {
    if (_points != null) return _points!;
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_cacheKey);
    final date = DateTime.tryParse(prefs.getString(_cacheDateKey) ?? '');
    final fresh = date != null && DateTime.now().difference(date) < _refreshEvery;
    if (cached != null && fresh) return _points = _decode(cached);
    try {
      final points = await _download();
      if (points.isNotEmpty) {
        await prefs.setString(_cacheKey, _encode(points));
        await prefs.setString(_cacheDateKey, DateTime.now().toIso8601String());
        return _points = points;
      }
    } catch (_) {
      // offline: fall back to the cached list, even if old
    }
    return _points = cached == null ? const [] : _decode(cached);
  }

  Future<List<Camera>> _download() async {
    final meta = await _client.get(Uri.parse(_datasetApi)).timeout(const Duration(seconds: 15));
    if (meta.statusCode != 200) return const [];
    final resources = (jsonDecode(utf8.decode(meta.bodyBytes)) as Map)['resources'] as List;
    final csvs = resources
        .cast<Map>()
        .where((r) => (r['format'] as String? ?? '').toLowerCase() == 'csv')
        .toList()
      ..sort((a, b) => (b['last_modified'] as String? ?? '').compareTo(a['last_modified'] as String? ?? ''));
    if (csvs.isEmpty) return const [];
    final res = await _client.get(Uri.parse(csvs.first['url'] as String)).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) return const [];
    return parseCameras(_decodeText(res.bodyBytes));
  }

  static String _decodeText(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }

  /// Parses the CSV without relying on exact column names: the delimiter is
  /// guessed and the latitude/longitude columns are found by name.
  static List<LatLon> parseCsv(String text) => [for (final c in parseCameras(text)) c.position];

  /// Route tolerance for a coordinate written with [decimals] decimals: the
  /// rounding alone can move it by half a unit of the last decimal.
  static double toleranceFor(int decimals) {
    final rounding = 0.5 * math.pow(10, -decimals) * 111000;
    return math.min(maxTolerance, baseTolerance + rounding);
  }

  static int _decimals(String s) {
    final t = s.trim().replaceAll(',', '.');
    final dot = t.indexOf('.');
    return dot < 0 ? 0 : t.length - dot - 1;
  }

  static List<Camera> parseCameras(String text) {
    final lines = const LineSplitter().convert(text).where((l) => l.trim().isNotEmpty).toList();
    if (lines.length < 2) return const [];
    final delimiter = lines.first.split(';').length >= lines.first.split(',').length ? ';' : ',';
    List<String> cells(String l) => l.split(delimiter).map((c) => c.trim().replaceAll('"', '')).toList();
    final header = cells(lines.first).map((h) => h.toLowerCase()).toList();
    final latIdx = header.indexWhere((h) => h.contains('lat'));
    final lonIdx = header.indexWhere((h) => h.contains('lon') || h.contains('lng'));
    if (latIdx < 0 || lonIdx < 0) return const [];
    double? num(String s) => double.tryParse(s.replaceAll(',', '.'));
    final out = <Camera>[];
    for (final l in lines.skip(1)) {
      final c = cells(l);
      if (c.length <= math.max(latIdx, lonIdx)) continue;
      final lat = num(c[latIdx]), lon = num(c[lonIdx]);
      if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) continue;
      final decimals = math.min(_decimals(c[latIdx]), _decimals(c[lonIdx]));
      out.add(Camera(LatLon(lat, lon), toleranceFor(decimals)));
    }
    return out;
  }

  static String _encode(List<Camera> pts) =>
      jsonEncode([for (final p in pts) [p.position.lat, p.position.lon, p.toleranceMeters]]);
  static List<Camera> _decode(String s) => [
        for (final e in jsonDecode(s) as List)
          Camera(
            LatLon(((e as List)[0] as num).toDouble(), (e[1] as num).toDouble()),
            e.length > 2 ? (e[2] as num).toDouble() : baseTolerance,
          ),
      ];

  /// Danger zones along [route]. Uses the cached camera list when offline.
  Future<List<DangerZone>> zonesFor(RouteResult route) async =>
      zonesFromCameras(await _load(), route);

  static List<DangerZone> zonesFrom(List<LatLon> cameras, RouteResult route) =>
      zonesFromCameras([for (final c in cameras) Camera(c)], route);

  static List<DangerZone> zonesFromCameras(List<Camera> cameras, RouteResult route) {
    if (route.points.length < 2 || cameras.isEmpty) return const [];
    var s = 90.0, n = -90.0, w = 180.0, e = -180.0;
    for (final p in route.points) {
      s = math.min(s, p.lat);
      n = math.max(n, p.lat);
      w = math.min(w, p.lon);
      e = math.max(e, p.lon);
    }
    const pad = 0.003;
    final total = route.cumulated.last;
    final zones = <DangerZone>[];
    for (final camera in cameras) {
      final c = camera.position;
      if (c.lat < s - pad || c.lat > n + pad || c.lon < w - pad || c.lon > e + pad) continue;
      final proj = projectOnPolyline(c, route.points);
      if (proj.distanceToLine > camera.toleranceMeters) continue;
      final length = _zoneLength(route, proj.alongMeters);
      // The camera sits at a stable pseudo-random place inside the zone, so
      // the zone does not reveal where it is.
      final seed = (c.lat * 1e5).round() ^ (c.lon * 1e5).round();
      final offset = math.Random(seed).nextDouble() * length;
      final start = (proj.alongMeters - offset).clamp(0.0, total);
      zones.add(DangerZone(start, (start + length).clamp(0.0, total)));
    }
    zones.sort((a, b) => a.startMeters.compareTo(b.startMeters));
    // Merge overlapping zones.
    final merged = <DangerZone>[];
    for (final z in zones) {
      if (merged.isNotEmpty && z.startMeters <= merged.last.endMeters) {
        final last = merged.removeLast();
        merged.add(DangerZone(last.startMeters, math.max(last.endMeters, z.endMeters)));
      } else {
        merged.add(z);
      }
    }
    return merged;
  }

  /// Legal zone lengths: 4 km on motorways, 300 m in town (50 km/h or
  /// less), 2 km elsewhere.
  static double _zoneLength(RouteResult route, double along) {
    if (route.isMotorwayAt(along)) return 4000;
    final limit = route.speedLimitAt(along);
    if (limit != null && limit <= 50) return 300;
    return 2000;
  }
}

/// Purple of the danger-zone banner and of the zone drawn on the route.
const dangerZoneColor = 0xFF8E24AA;

/// The zone the driver at [along] meters is in, or the next one starting
/// within [DangerZoneService.announceMeters]; null otherwise.
DangerZone? nextDangerZone(List<DangerZone> zones, double along) {
  for (final z in zones) {
    if (along > z.endMeters) continue;
    if (z.startMeters - along <= DangerZoneService.announceMeters) return z;
    return null; // zones are sorted: the next ones are even further
  }
  return null;
}
