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
/// Used only for the current calculation (never stored): the on-device engine
/// counts the jammed streets slower (see jam_costs.dart), and TomTom's live
/// travel time then decides whether its route really is faster.
class TrafficJamsService {
  final http.Client _client;
  TrafficJamsService([http.Client? client]) : _client = client ?? http.Client();

  /// TomTom refuses boxes larger than 10,000 km².
  static const _maxAreaKm2 = 9000.0;

  /// Jams worth avoiding: moderate or major delay, or at least a minute
  /// lost, plus closed roads.
  static bool worthAvoiding(int category, int magnitude, int delay) =>
      category == 8 || (category == 6 && (magnitude >= 2 || delay >= 60));

  /// How long an answer may be reused by later calculations: what its cache
  /// headers allow (TomTom's terms, 11.4), and never more than 2 minutes since
  /// jams change. Zero without such a header.
  static Duration reusableFor(Map<String, String> headers) {
    final control = (headers['cache-control'] ?? '').toLowerCase();
    if (control.contains('no-store') || control.contains('no-cache')) return Duration.zero;
    final maxAge = int.tryParse(RegExp(r'max-age\s*=\s*"?(\d+)').firstMatch(control)?.group(1) ?? '') ?? 0;
    final age = int.tryParse(headers['age'] ?? '') ?? 0;
    return Duration(seconds: (maxAge - age).clamp(0, 120).toInt());
  }

  /// Set when TomTom refuses because the quota is spent: jam avoidance is
  /// then off, and the screen says so. Cleared by the next answer.
  bool quotaReached = false;

  /// Answers that their headers allow to reuse.
  final List<_CachedBox> _cache = [];

  /// Jams in the area of [route]. Long trips are cut into up to 4 parts that
  /// each fit TomTom's box limit. The free quota is small (2,500 requests a
  /// month): routes of the same [calculation] inside one box share one answer.
  Future<List<Jam>> around(List<LatLon> route, {JamCalculation? calculation}) async {
    if (Config.tomtomKey.isEmpty || route.isEmpty) return const [];
    final jams = await _around(route, 4, calculation ?? JamCalculation());
    // A jam across two boxes comes twice, and must not count twice.
    final seen = <(double, double, double, double, int)>{};
    return [
      for (final j in jams)
        if (seen.add((j.line.first.lat, j.line.first.lon, j.line.last.lat, j.line.last.lon, j.delaySeconds))) j,
    ];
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

  Future<List<Jam>> _around(List<LatLon> route, int maxParts, JamCalculation calculation) async {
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
        _around(route.sublist(0, half + 1), maxParts ~/ 2, calculation),
        _around(route.sublist(half), maxParts ~/ 2, calculation),
      ]);
      return [...parts[0], ...parts[1]];
    }
    final now = DateTime.now();
    _cache.removeWhere((c) => !now.isBefore(c.until!));
    for (final c in [...calculation._boxes, ..._cache]) {
      if (c.south <= minLat && c.north >= maxLat && c.west <= minLon && c.east >= maxLon) return c.jams;
    }
    late final _CachedBox entry;
    entry = _CachedBox(minLat, minLon, maxLat, maxLon, _fetch(minLat, minLon, maxLat, maxLon, (reusable) {
      if (reusable == Duration.zero) return;
      entry.until = DateTime.now().add(reusable);
      _cache.add(entry);
    }));
    calculation._boxes.add(entry);
    try {
      return await entry.jams;
    } catch (_) {
      calculation._boxes.remove(entry);
      rethrow;
    }
  }

  Future<List<Jam>> _fetch(double minLat, double minLon, double maxLat, double maxLon,
      void Function(Duration reusable) onAnswer) async {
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
    final jams = parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
    onAnswer(reusableFor(res.headers));
    return jams;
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

/// One route calculation (its three modes together): the jams asked for it,
/// dropped with it.
class JamCalculation {
  final List<_CachedBox> _boxes = [];

  /// Jams already placed on the engine's roads (see `JamCosts`).
  final placed = <Jam, Future<SlowLine?>>{};
}

/// A road counted [factor] times slower than it is.
class SlowLine {
  final List<LatLon> points;
  final double factor;
  const SlowLine(this.points, this.factor);
}

class _CachedBox {
  final double south, west, north, east;
  final Future<List<Jam>> jams;

  /// Set when later calculations may reuse this answer.
  DateTime? until;
  _CachedBox(this.south, this.west, this.north, this.east, this.jams);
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
