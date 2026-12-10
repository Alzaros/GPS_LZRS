import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../geo.dart';

/// Traffic lights and stop signs along a route.
class ControlCount {
  final int signals;
  final int stops;
  const ControlCount(this.signals, this.stops);

  /// Expected extra wait (seconds) used only to break ties between close
  /// alternatives. TomTom live times already include typical waits, so these
  /// weights stay small.
  int get penaltySeconds => signals * 15 + stops * 5;
}

/// Fetches traffic signals and stop signs from OpenStreetMap (Overpass API)
/// and counts the ones a route goes through.
class SignalsService {
  final http.Client _client;
  SignalsService([http.Client? client]) : _client = client ?? http.Client();

  _Box? _cachedBox;
  List<_Node> _cachedNodes = const [];

  /// Max area queried, to keep Overpass requests light (city trips).
  static const _maxSpanDegrees = 0.6;

  Future<List<ControlCount>?> count(List<List<LatLon>> routes) async {
    final box = _Box.around(routes.expand((r) => r).toList(), pad: 0.005);
    if (box.latSpan > _maxSpanDegrees || box.lonSpan > _maxSpanDegrees) return null;
    final nodes = await _nodes(box);
    if (nodes == null) return null;
    return [for (final r in routes) _countOn(r, nodes)];
  }

  Future<List<_Node>?> _nodes(_Box box) async {
    final cached = _cachedBox;
    if (cached != null && cached.contains(box)) return _cachedNodes;
    final query = '[out:json][timeout:15];'
        'node["highway"~"^(traffic_signals|stop)\$"](${box.south},${box.west},${box.north},${box.east});'
        'out;';
    try {
      final res = await _client
          .post(Uri.https('overpass-api.de', '/api/interpreter'), body: {'data': query})
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      _cachedNodes = [
        for (final e in json['elements'] as List? ?? const [])
          _Node(
            LatLon((e['lat'] as num).toDouble(), (e['lon'] as num).toDouble()),
            (e['tags'] as Map?)?['highway'] == 'traffic_signals',
          ),
      ];
      _cachedBox = box;
      return _cachedNodes;
    } catch (_) {
      return null; // offline or Overpass busy: fall back to TomTom times only
    }
  }

  ControlCount _countOn(List<LatLon> route, List<_Node> nodes) {
    final box = _Box.around(route, pad: 0.0005);
    final signalsAt = <double>[];
    final stopsAt = <double>[];
    for (final n in nodes) {
      if (!box.containsPoint(n.position)) continue;
      final p = projectOnPolyline(n.position, route);
      if (p.distanceToLine > 12) continue;
      (n.isSignal ? signalsAt : stopsAt).add(p.alongMeters);
    }
    return ControlCount(_clusters(signalsAt), _clusters(stopsAt));
  }

  /// One junction often has several signal nodes: count those closer than
  /// 60 m along the route as one.
  int _clusters(List<double> along) {
    along.sort();
    var count = 0;
    double? last;
    for (final a in along) {
      if (last == null || a - last > 60) count++;
      last = a;
    }
    return count;
  }
}

class _Node {
  final LatLon position;
  final bool isSignal;
  const _Node(this.position, this.isSignal);
}

class _Box {
  final double south, west, north, east;
  const _Box(this.south, this.west, this.north, this.east);

  factory _Box.around(List<LatLon> pts, {required double pad}) {
    var s = 90.0, w = 180.0, n = -90.0, e = -180.0;
    for (final p in pts) {
      s = math.min(s, p.lat);
      n = math.max(n, p.lat);
      w = math.min(w, p.lon);
      e = math.max(e, p.lon);
    }
    return _Box(s - pad, w - pad, n + pad, e + pad);
  }

  double get latSpan => north - south;
  double get lonSpan => east - west;

  bool contains(_Box o) => o.south >= south && o.north <= north && o.west >= west && o.east <= east;
  bool containsPoint(LatLon p) => p.lat >= south && p.lat <= north && p.lon >= west && p.lon <= east;
}
