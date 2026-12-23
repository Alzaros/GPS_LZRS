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

  /// Legal zone length when the road is only known from the camera list.
  final double zoneMeters;
  const Camera(this.position,
      [this.toleranceMeters = DangerZoneService.baseTolerance, this.zoneMeters = 2000]);
}

/// A danger zone on the map when there is no route to draw it along: a disc
/// as wide as the legal zone, with the camera anywhere inside.
class DangerArea {
  final LatLon center;
  final double radiusMeters;
  const DangerArea(this.center, this.radiusMeters);
}

/// Loads the official fixed speed camera list (Ministère de l'Intérieur,
/// data.gouv.fr, Licence Ouverte) and turns it into danger zones on a route.
class DangerZoneService {
  static const _datasetApi = 'https://www.data.gouv.fr/api/1/datasets/liste-des-radars-fixes-en-france/';
  static const _cacheKey = 'radar_points_v3';
  static const _cacheDateKey = 'radar_points_date_v3';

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
  Future<List<Camera>>? _pending;

  /// The map and a route may ask at the same time: one download for both.
  Future<List<Camera>> _load() => _pending ??= _loadOnce().whenComplete(() => _pending = null);

  Future<List<Camera>> _loadOnce() async {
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
    // Nothing at all: try again for the next route.
    return cached == null ? const [] : _points = _decode(cached);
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
    final limitIdx = header.indexWhere((h) => h.startsWith('vma'));
    final typeIdx = header.indexWhere((h) => h.startsWith('type'));
    double? num(String s) => double.tryParse(s.replaceAll(',', '.'));
    final out = <Camera>[];
    for (final l in lines.skip(1)) {
      final c = cells(l);
      if (c.length <= math.max(latIdx, lonIdx)) continue;
      final lat = num(c[latIdx]), lon = num(c[lonIdx]);
      if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) continue;
      final decimals = math.min(_decimals(c[latIdx]), _decimals(c[lonIdx]));
      out.add(Camera(LatLon(lat, lon), toleranceFor(decimals),
          zoneMetersFor(limitIdx < 0 || limitIdx >= c.length ? null : num(c[limitIdx]),
              typeIdx < 0 || typeIdx >= c.length ? '' : c[typeIdx])));
    }
    return out;
  }

  /// Zone length from the list's speed limit. Red-light cameras (ETFR) have
  /// none and stand in town; any other unknown gets the longer zone.
  static double zoneMetersFor(double? limit, String type) {
    if (limit == null) return type == 'ETFR' ? 300 : 2000;
    if (limit >= 110) return 4000;
    return limit <= 50 ? 300 : 2000;
  }

  /// Danger areas of the whole country, for the map without a trip.
  Future<List<DangerArea>> areas() async => areasFrom(await _load());

  /// The disc is moved off the camera by a stable pseudo-random distance, in
  /// a random direction: the centre says nothing about the exact place.
  static List<DangerArea> areasFrom(List<Camera> cameras) => [
        for (final c in cameras)
          () {
            final p = c.position;
            final radius = c.zoneMeters / 2;
            final random = math.Random(((p.lat * 1e5).round() * 31) ^ (p.lon * 1e5).round());
            final away = radius * 0.95 * math.sqrt(random.nextDouble());
            final angle = random.nextDouble() * 2 * math.pi;
            return DangerArea(
              LatLon(
                p.lat + away * math.cos(angle) / 111195,
                p.lon + away * math.sin(angle) / (111195 * math.cos(p.lat * math.pi / 180)),
              ),
              radius,
            );
          }(),
      ];

  static String _encode(List<Camera> pts) =>
      jsonEncode([for (final p in pts) [p.position.lat, p.position.lon, p.toleranceMeters, p.zoneMeters]]);
  static List<Camera> _decode(String s) => [
        for (final e in jsonDecode(s) as List)
          Camera(
            LatLon(((e as List)[0] as num).toDouble(), (e[1] as num).toDouble()),
            e.length > 2 ? (e[2] as num).toDouble() : baseTolerance,
            e.length > 3 ? (e[3] as num).toDouble() : 2000,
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
      final proj = projectOnPolyline(c, route.points, cumulated: route.cumulated);
      if (proj.distanceToLine > camera.toleranceMeters) continue;
      // Just behind the start: already passed, not on this route.
      if (proj.alongMeters < 1 && _isBehind(c, route.points)) continue;
      final length = _zoneLength(route, proj.alongMeters);
      // The camera sits at a stable pseudo-random place inside the zone, so
      // the zone does not reveal where it is.
      final seed = (c.lat * 1e5).round() ^ (c.lon * 1e5).round();
      final offset = math.Random(seed).nextDouble() * length;
      // A route starting inside the zone keeps the zone's real end (it must
      // not start again at full length).
      final start = proj.alongMeters - offset;
      zones.add(DangerZone(start.clamp(0.0, total), (start + length).clamp(0.0, total)));
    }
    return mergeZones(zones);
  }

  /// True when [c] is behind the first point of [line], seen in its direction.
  static bool _isBehind(LatLon c, List<LatLon> line) {
    final a = line.first;
    final b = line.firstWhere((p) => distanceMeters(a, p) > 1, orElse: () => line.last);
    final k = math.pow(math.cos(a.lat * math.pi / 180), 2);
    return (c.lat - a.lat) * (b.lat - a.lat) + (c.lon - a.lon) * (b.lon - a.lon) * k < 0;
  }

  /// Sorted zones, overlapping ones joined.
  static List<DangerZone> mergeZones(List<DangerZone> all) {
    final zones = [...all]..sort((a, b) => a.startMeters.compareTo(b.startMeters));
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

/// Zones of a route after a traffic refresh: same roads, but the route now
/// starts at the car. They are moved, not looked up again: once the camera
/// is behind the car the lookup would drop the zone, giving its place away.
List<DangerZone> shiftZones(List<DangerZone> zones, double oldTotal, double newTotal) => [
      for (final z in zones)
        if (z.endMeters + newTotal - oldTotal > 0)
          DangerZone(
            (z.startMeters + newTotal - oldTotal).clamp(0.0, newTotal).toDouble(),
            (z.endMeters + newTotal - oldTotal).clamp(0.0, newTotal).toDouble(),
          ),
    ];

/// The part of the zone the car is in ([along] on [old]) that the new route
/// [next], starting at the car, still follows. Null when the car is in no
/// zone or leaves that road at once.
DangerZone? carriedZone(List<DangerZone> zones, double along, RouteResult old, RouteResult next) {
  for (final z in zones) {
    if (along < z.startMeters || along >= z.endMeters) continue;
    final rest = sliceLine(old.points, old.cumulated, along, z.endMeters);
    if (rest.length < 2) return null;
    final left = math.min(z.endMeters - along, next.cumulated.last);
    var end = 0.0;
    for (var d = 0.0; d <= left; d += 50) {
      final part = sliceLine(next.points, next.cumulated, d, d + 1);
      if (part.isEmpty || projectOnPolyline(part.first, rest).distanceToLine > 40) break;
      end = math.min(d + 50, left);
    }
    return end > 0 ? DangerZone(0, end) : null;
  }
  return null;
}
