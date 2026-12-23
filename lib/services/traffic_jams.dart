import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../config.dart';
import '../geo.dart';

/// A live jam or closure reported by TomTom, with its road geometry.
class Jam {
  final List<LatLon> line;
  final int delaySeconds;
  final bool closed;
  const Jam(this.line, this.delaySeconds, {this.closed = false});
}

/// Live jams and closures from the TomTom Traffic Incident Details API.
///
/// Used only for the current request (never stored): the on-device engine
/// is asked for a variant that avoids the jammed streets, and TomTom's live
/// travel time then decides whether that variant really is faster.
class TrafficJamsService {
  final http.Client _client;
  TrafficJamsService([http.Client? client]) : _client = client ?? http.Client();

  /// TomTom refuses boxes larger than 10,000 km².
  static const _maxAreaKm2 = 9000.0;

  /// Jams worth avoiding: moderate or major delay, or at least a minute
  /// lost, plus closed roads.
  static bool worthAvoiding(int category, int magnitude, int delay) =>
      category == 8 || (category == 6 && (magnitude >= 2 || delay >= 60));

  /// Incidents change slowly and the free quota is small (2,500 requests a
  /// month): an answer is reused this long for any route inside its box.
  static const cacheFor = Duration(minutes: 2);

  /// Set when TomTom refuses because the quota is spent: jam avoidance is
  /// then off, and the screen says so. Cleared by the next answer.
  bool quotaReached = false;

  final List<_CachedBox> _cache = [];

  /// Jams along [route]. Long trips are cut into up to 4 parts that each fit
  /// TomTom's box limit.
  Future<List<Jam>> around(List<LatLon> route) async {
    if (Config.tomtomKey.isEmpty || route.isEmpty) return const [];
    return _around(route, 4);
  }

  /// Why the map's traffic tiles would not show, or null when they answer.
  /// The map itself drops refused tiles silently. Throws without network.
  Future<int?> tileRefusal(LatLon at) async {
    const zoom = 12;
    final n = 1 << zoom;
    final lat = at.lat * math.pi / 180;
    final x = ((at.lon + 180) / 360 * n).floor();
    final y = ((1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * n).floor();
    for (final template in [Config.trafficTiles(false), Config.incidentTiles]) {
      final url = template.replaceAll('{z}', '$zoom').replaceAll('{x}', '$x').replaceAll('{y}', '$y');
      final res = await _client.get(Uri.parse(url)).timeout(Config.httpTimeout);
      if (res.statusCode >= 400) return res.statusCode;
    }
    return null;
  }

  Future<List<Jam>> _around(List<LatLon> route, int maxParts) async {
    var minLat = route.first.lat, maxLat = minLat, minLon = route.first.lon, maxLon = minLon;
    for (final p in route) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    const pad = 0.01; // about 1 km
    // Rounded outwards to 0.05°, so near-identical routes share one request.
    double down(double v) => ((v - pad) * 20).floor() / 20;
    double up(double v) => ((v + pad) * 20).ceil() / 20;
    minLat = down(minLat);
    maxLat = up(maxLat);
    minLon = down(minLon);
    maxLon = up(maxLon);
    final area = distanceMeters(LatLon(minLat, minLon), LatLon(maxLat, minLon)) *
        distanceMeters(LatLon(minLat, minLon), LatLon(minLat, maxLon)) /
        1e6;
    if (area > _maxAreaKm2) {
      if (maxParts < 2 || route.length < 4) return const [];
      final half = route.length ~/ 2;
      final parts = await Future.wait([
        _around(route.sublist(0, half + 1), maxParts ~/ 2),
        _around(route.sublist(half), maxParts ~/ 2),
      ]);
      return [...parts[0], ...parts[1]];
    }
    final now = DateTime.now();
    _cache.removeWhere((c) => now.difference(c.at) > cacheFor);
    for (final c in _cache) {
      if (c.south <= minLat && c.north >= maxLat && c.west <= minLon && c.east >= maxLon) return c.jams;
    }
    final entry = _CachedBox(minLat, minLon, maxLat, maxLon, now, _fetch(minLat, minLon, maxLat, maxLon));
    _cache.add(entry);
    try {
      return await entry.jams;
    } catch (_) {
      _cache.remove(entry);
      rethrow;
    }
  }

  Future<List<Jam>> _fetch(double minLat, double minLon, double maxLat, double maxLon) async {

    final uri = Uri.https('api.tomtom.com', '/traffic/services/5/incidentDetails', {
      'key': Config.tomtomKey,
      'bbox': '$minLon,$minLat,$maxLon,$maxLat',
      'fields': '{incidents{geometry{type,coordinates},properties{iconCategory,magnitudeOfDelay,delay}}}',
      'categoryFilter': '6,8',
      'timeValidityFilter': 'present',
    });
    final res = await _client.get(uri).timeout(Config.httpTimeout);
    if (res.statusCode == 403 || res.statusCode == 429) quotaReached = true;
    if (res.statusCode != 200) throw http.ClientException('HTTP ${res.statusCode}');
    quotaReached = false;
    return parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
  }

  static List<Jam> parse(Map<String, dynamic> json) {
    final jams = <Jam>[];
    for (final i in (json['incidents'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final geometry = i['geometry'] as Map<String, dynamic>?;
      final props = i['properties'] as Map<String, dynamic>? ?? const {};
      if (geometry?['type'] != 'LineString') continue;
      final category = (props['iconCategory'] as num?)?.toInt() ?? 0;
      final magnitude = (props['magnitudeOfDelay'] as num?)?.toInt() ?? 0;
      final delay = (props['delay'] as num?)?.toInt() ?? 0;
      if (!worthAvoiding(category, magnitude, delay)) continue;
      final line = [
        for (final c in (geometry!['coordinates'] as List).cast<List>())
          LatLon((c[1] as num).toDouble(), (c[0] as num).toDouble()),
      ];
      if (line.length >= 2) jams.add(Jam(line, delay, closed: category == 8));
    }
    return jams;
  }
}

class _CachedBox {
  final double south, west, north, east;
  final DateTime at;
  final Future<List<Jam>> jams;
  const _CachedBox(this.south, this.west, this.north, this.east, this.at, this.jams);
}

/// Points on the jams that lie on [route], for Valhalla's `exclude_locations`
/// (each point removes the street it sits on). Points are taken at segment
/// midpoints, about every [spacing] meters, worst jams first, away from the
/// start and the destination, and capped at Valhalla's limit of 50.
List<LatLon> jamExclusions(List<Jam> jams, List<LatLon> route,
    {double onRouteMeters = 25, double spacing = 150, int maxPoints = 50}) {
  if (route.length < 2) return const [];
  final start = route.first, end = route.last;
  final sorted = [...jams]
    ..sort((a, b) {
      if (a.closed != b.closed) return a.closed ? -1 : 1;
      return b.delaySeconds.compareTo(a.delaySeconds);
    });
  final out = <LatLon>[];
  for (final jam in sorted) {
    var sinceLast = spacing; // take the first eligible point
    for (var i = 0; i < jam.line.length - 1; i++) {
      final a = jam.line[i], b = jam.line[i + 1];
      sinceLast += distanceMeters(a, b);
      if (sinceLast < spacing) continue;
      final mid = LatLon((a.lat + b.lat) / 2, (a.lon + b.lon) / 2);
      if (distanceMeters(mid, start) < 200 || distanceMeters(mid, end) < 200) continue;
      if (projectOnPolyline(mid, route).distanceToLine > onRouteMeters) continue;
      out.add(mid);
      sinceLast = 0;
      if (out.length >= maxPoints) return out;
    }
  }
  return out;
}
