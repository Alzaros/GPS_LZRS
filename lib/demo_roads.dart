import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'geo.dart';
import 'i18n.dart';
import 'services/routing.dart';

/// Bordeaux street map of the web preview (web/preview/roads.json, made from
/// OpenStreetMap by tool/preview/osm_roads.py) and a small router on it, so
/// simulated trips follow real streets. Demo mode only.
class DemoRoads {
  DemoRoads._(this.bbox, this.roads, this.water) {
    _buildGraph();
  }

  /// [west, south, east, north].
  final List<double> bbox;

  /// (class 0 motorway .. 5 residential, oneway, name, points).
  final List<(int, bool, String, List<LatLon>)> roads;
  final List<List<LatLon>> water;

  static DemoRoads? _loaded;
  static Future<DemoRoads?>? _loading;

  /// Loads the street map once; null when the file is missing.
  static Future<DemoRoads?> load() => _loading ??= () async {
        try {
          final res = await http.get(Uri.base.resolve('preview/roads.json'));
          if (res.statusCode != 200) return null;
          return _loaded = parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
        } catch (_) {
          return null;
        }
      }();

  static DemoRoads? get loaded => _loaded;

  /// Parks, and buildings of the centre with their height `h`, as GeoJSON
  /// (web/preview/city.json, made from IGN data by
  /// tool/preview/ign_buildings.mjs); empty when the file is missing.
  static Future<({Map<String, dynamic> parks, Map<String, dynamic> buildings})> loadCity() => _city ??= () async {
        var j = const <String, dynamic>{};
        try {
          final res = await http.get(Uri.base.resolve('preview/city.json'));
          if (res.statusCode == 200) j = jsonDecode(res.body) as Map<String, dynamic>;
        } catch (_) {
          // the streets are enough
        }
        final parks = j['parks'] as List? ?? const [], buildings = j['buildings'] as List? ?? const [];
        return (
          parks: _polygons([for (final p in parks) (0, p as List)]),
          buildings: _polygons([for (final b in buildings) ((b as List).first as int, b.sublist(1))]),
        );
      }();
  static Future<({Map<String, dynamic> parks, Map<String, dynamic> buildings})>? _city;

  /// Rings stored as a first point then differences, in 1e-5 degrees.
  static Map<String, dynamic> _polygons(List<(int, List)> rings) => {
        'type': 'FeatureCollection',
        'features': [
          for (final (height, flat) in rings)
            {
              'type': 'Feature',
              'properties': {'h': height},
              'geometry': {
                'type': 'Polygon',
                'coordinates': [_ring(flat)],
              },
            },
        ],
      };

  static List<List<double>> _ring(List flat) {
    var x = 0, y = 0;
    return [
      for (var i = 0; i + 1 < flat.length; i += 2)
        [(x += flat[i] as int) / 1e5, (y += flat[i + 1] as int) / 1e5],
    ];
  }

  static DemoRoads parse(Map<String, dynamic> j) {
    List<LatLon> pts(List flat) => [
          for (var i = 0; i + 1 < flat.length; i += 2)
            LatLon((flat[i + 1] as num).toDouble(), (flat[i] as num).toDouble()),
        ];
    return DemoRoads._(
      [for (final v in j['bbox'] as List) (v as num).toDouble()],
      [
        for (final r in j['roads'] as List)
          ((r as List)[0] as int, r[1] == 1, r[2] as String, pts(r[3] as List)),
      ],
      [for (final w in j['water'] as List? ?? const []) pts(w as List)],
    );
  }

  /// Preview search: streets whose name contains every word of [query]
  /// (accents and case ignored, a leading house number skipped), as
  /// (name, position in the middle of the street), up to [limit].
  List<(String, LatLon)> findStreets(String query, {int limit = 8}) {
    final words = normalize(query)
        .replaceFirst(RegExp(r'^\d+\s*(bis|ter)?\s*,?\s*'), '')
        .split(RegExp(r'\s+'))
        .where((w) => w.length > 1)
        .toList();
    if (words.isEmpty) return const [];
    final out = <(String, LatLon)>[];
    final seen = <String>{};
    for (final r in roads) {
      final name = r.$3;
      if (name.isEmpty || seen.contains(name)) continue;
      final n = normalize(name);
      if (!words.every(n.contains)) continue;
      seen.add(name);
      out.add((name, r.$4[r.$4.length ~/ 2]));
      if (out.length >= limit) break;
    }
    return out;
  }

  static String normalize(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[éèêë]'), 'e')
      .replaceAll(RegExp('[àâä]'), 'a')
      .replaceAll(RegExp('[îï]'), 'i')
      .replaceAll(RegExp('[ôö]'), 'o')
      .replaceAll(RegExp('[ùûü]'), 'u')
      .replaceAll('ç', 'c')
      .replaceAll(RegExp("[-']"), ' ');

  bool contains(LatLon p) => p.lon >= bbox[0] && p.lat >= bbox[1] && p.lon <= bbox[2] && p.lat <= bbox[3];

  // ------------------------------------------------------------------ map

  /// Roads as GeoJSON lines with a `c` (class) property, for the map style.
  Map<String, dynamic> roadsGeoJson() => {
        'type': 'FeatureCollection',
        'features': [
          for (final r in roads)
            {
              'type': 'Feature',
              'properties': {'c': r.$1},
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  for (final p in r.$4) [p.lon, p.lat],
                ],
              },
            },
        ],
      };

  /// Invented jams and closed streets with TomTom's incident tags
  /// (category 6 jam, 8 road closed), to see them without a trip.
  Map<String, dynamic> incidentsGeoJson() {
    const incidents = {
      'Boulevard Pierre 1er': (6, 2), // crosses a real danger zone,
      'Cours Victor Hugo': (6, 1),
      'Quai des Chartrons': (6, 3),
      "Cours d'Albret": (8, 4),
    };
    return {
      'type': 'FeatureCollection',
      'features': [
        for (final r in roads)
          if (incidents[r.$3] case (final category, final magnitude))
            {
              'type': 'Feature',
              'properties': {'icon_category_0': category, 'magnitude': magnitude},
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  for (final p in r.$4) [p.lon, p.lat],
                ],
              },
            },
      ],
    };
  }

  Map<String, dynamic> waterGeoJson() => {
        'type': 'FeatureCollection',
        'features': [
          for (final w in water)
            if (w.length >= 4)
              {
                'type': 'Feature',
                'properties': <String, dynamic>{},
                'geometry': {
                  'type': 'Polygon',
                  'coordinates': [
                    [
                      for (final p in w) [p.lon, p.lat],
                    ],
                  ],
                },
              },
        ],
      };

  // ---------------------------------------------------------------- graph

  final _nodes = <LatLon>[];
  final _index = <String, int>{};

  /// Per node: (to, meters, road index).
  final _edges = <List<(int, double, int)>>[];

  /// Average speeds actually reached in town (lights, priorities, parked
  /// cars), not the legal limits: Bordeaux streets rarely average more than
  /// 20-30 km/h even with no traffic.
  static const _kmh = [85.0, 65.0, 38.0, 34.0, 30.0, 24.0];

  /// Seconds lost at each crossing (3+ streets meet), at a crossing with a
  /// main road (in town almost always traffic lights, often a tram too:
  /// average wait), and at each turn.
  static const _crossingSeconds = 3.0;
  static const _lightSeconds = 10.0;
  static const _turnSeconds = 6.0;

  /// Per node: 0 = plain point, 1 = crossing, 2 = crossing with a main road.
  late final List<int> _junction = () {
    final names = List.generate(_nodes.length, (_) => <String>{});
    final seen = List.generate(_nodes.length, (_) => <int>{});
    final main = List<bool>.filled(_nodes.length, false);
    for (var u = 0; u < _nodes.length; u++) {
      for (final (v, _, ri) in _edges[u]) {
        seen[u].add(v);
        seen[v].add(u);
        final r = roads[ri];
        names[u].add(r.$3);
        names[v].add(r.$3);
        if (r.$1 >= 2 && r.$1 <= 3) main[u] = main[v] = true;
      }
    }
    return [
      for (var i = 0; i < _nodes.length; i++)
        // A real crossing joins different streets (not a bend or a split of
        // the same one).
        seen[i].length <= 2 || names[i].length < 2 ? 0 : (main[i] ? 2 : 1),
    ];
  }();

  /// Seconds to drive edge u->v of road [ri], coming from road [prevRoad].
  double _edgeSeconds(int v, double meters, int ri, int prevRoad) {
    var t = meters / (_kmh[roads[ri].$1] / 3.6);
    final j = _junction[v];
    if (j == 1) t += _crossingSeconds;
    if (j == 2) t += _lightSeconds;
    if (prevRoad >= 0 && prevRoad != ri && roads[prevRoad].$3 != roads[ri].$3) t += _turnSeconds;
    return t;
  }
  static const _limits = [90, 90, 50, 50, 50, 30];

  int _node(LatLon p) {
    final key = '${p.lat.toStringAsFixed(5)},${p.lon.toStringAsFixed(5)}';
    return _index.putIfAbsent(key, () {
      _nodes.add(p);
      _edges.add([]);
      return _nodes.length - 1;
    });
  }

  void _buildGraph() {
    for (var ri = 0; ri < roads.length; ri++) {
      final r = roads[ri];
      final pts = r.$4;
      for (var i = 1; i < pts.length; i++) {
        final a = _node(pts[i - 1]), b = _node(pts[i]);
        if (a == b) continue;
        final d = distanceMeters(pts[i - 1], pts[i]);
        _edges[a].add((b, d, ri));
        if (!r.$2) _edges[b].add((a, d, ri));
      }
    }
  }

  /// Nodes of the largest connected street network (ignoring one-ways), so
  /// a trip never starts on an isolated bit of street.
  late final List<bool> _main = () {
    final n = _nodes.length;
    final und = List.generate(n, (_) => <int>[]);
    for (var u = 0; u < n; u++) {
      for (final (v, _, _) in _edges[u]) {
        und[u].add(v);
        und[v].add(u);
      }
    }
    final comp = List<int>.filled(n, -1);
    var best = -1, bestSize = 0;
    for (var s = 0; s < n; s++) {
      if (comp[s] >= 0) continue;
      var size = 0;
      final stack = [s];
      comp[s] = s;
      while (stack.isNotEmpty) {
        final u = stack.removeLast();
        size++;
        for (final v in und[u]) {
          if (comp[v] < 0) {
            comp[v] = s;
            stack.add(v);
          }
        }
      }
      if (size > bestSize) {
        bestSize = size;
        best = s;
      }
    }
    return [for (final c in comp) c == best];
  }();

  int _nearest(LatLon p) {
    var best = 0;
    var bestD = double.infinity;
    final k = math.cos(p.lat * math.pi / 180);
    for (var i = 0; i < _nodes.length; i++) {
      if (!_main[i] || _edges[i].isEmpty) continue;
      final dy = _nodes[i].lat - p.lat, dx = (_nodes[i].lon - p.lon) * k;
      final d = dx * dx + dy * dy;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  /// Fastest path by legal-ish speeds; [weight] scales each road class and
  /// [penalty] makes already used edges dearer (to get different routes).
  List<(int, int)>? _path(int from, int to, List<double> weight, Set<int> penalised) {
    final n = _nodes.length;
    final dist = List<double>.filled(n, double.infinity);
    final prev = List<int>.filled(n, -1);
    final prevRoad = List<int>.filled(n, -1);
    final heap = _Heap();
    dist[from] = 0;
    heap.push(0, from);
    while (heap.isNotEmpty) {
      final (d, u) = heap.pop();
      if (d > dist[u]) continue;
      if (u == to) break;
      for (final (v, m, ri) in _edges[u]) {
        final c = roads[ri].$1;
        var cost = _edgeSeconds(v, m, ri, prevRoad[u]) * weight[c];
        if (penalised.contains(u * 31 + v)) cost *= 1.6;
        final nd = d + cost;
        if (nd < dist[v]) {
          dist[v] = nd;
          prev[v] = u;
          prevRoad[v] = ri;
          heap.push(nd, v);
        }
      }
    }
    if (from == to || prev[to] < 0) return null;
    final out = <(int, int)>[];
    for (var v = to; v != from; v = prev[v]) {
      out.add((v, prevRoad[v]));
    }
    out.add((from, prevRoad[out.last.$1]));
    return out.reversed.toList();
  }

  /// Up to three different routes for the trip in [mode]. A route's time
  /// does not depend on the mode (same streets, same time); the mode decides
  /// which streets are sought: Normal the quickest, Chill small streets.
  List<RouteResult> routes(LatLon a, LatLon b, RouteMode mode, RouteAvoid avoid) {
    List<double> w(List<double> base) => [
          avoid.motorways ? 50.0 : base[0],
          ...base.skip(1),
        ];
    // Road classes: motorway, trunk, primary, secondary, tertiary, local.
    final weight = switch (mode) {
      RouteMode.normal => w([1.0, 1.0, 1.0, 1.0, 1.0, 1.0]),
      RouteMode.chill => w([3.0, 2.5, 1.6, 1.1, 1.0, 1.0]),
    };
    final from = _nearest(a), to = _nearest(b);
    final used = <int>{};
    final out = <RouteResult>[];
    final seenKeys = <String>{};
    for (var k = 0; k < 4 && out.length < 3; k++) {
      final p = _path(from, to, weight, used);
      if (p == null) break;
      for (var i = 1; i < p.length; i++) {
        used.add(p[i - 1].$1 * 31 + p[i].$1);
      }
      final r = _toRoute(p, 'abc'[out.length]);
      final key = '${r.lengthMeters.round()}';
      if (seenKeys.add(key)) out.add(r);
    }
    return out;
  }

  RouteResult _toRoute(List<(int, int)> path, String label) {
    final pts = [for (final (n, _) in path) _nodes[n]];
    final cum = cumulativeDistances(pts);
    var seconds = 0.0, motorway = 0.0;
    final limits = <SpeedLimitSection>[];
    final ranges = <(double, double)>[];
    final maneuvers = <Maneuver>[];
    for (var i = 1; i < path.length; i++) {
      final c = roads[path[i].$2].$1;
      final seg = cum[i] - cum[i - 1];
      seconds += _edgeSeconds(path[i].$1, seg, path[i].$2, i > 1 ? path[i - 1].$2 : -1);
      if (c == 0) {
        motorway += seg;
        if (ranges.isNotEmpty && ranges.last.$2 == cum[i - 1]) {
          ranges[ranges.length - 1] = (ranges.last.$1, cum[i]);
        } else {
          ranges.add((cum[i - 1], cum[i]));
        }
      }
      if (limits.isNotEmpty && limits.last.kmh == _limits[c] && limits.last.endMeters == cum[i - 1]) {
        limits[limits.length - 1] = SpeedLimitSection(limits.last.startMeters, cum[i], _limits[c]);
      } else {
        limits.add(SpeedLimitSection(cum[i - 1], cum[i], _limits[c]));
      }
      // A turn where the street changes name.
      if (i + 1 < path.length && path[i + 1].$2 != path[i].$2) {
        final next = roads[path[i + 1].$2];
        final name = next.$3;
        if (name.isEmpty || name == roads[path[i].$2].$3) continue;
        final turn = _turnAngle(pts[i - 1], pts[i], pts[i + 1]);
        if (turn.abs() < 25) continue;
        final right = turn > 0;
        final sharp = turn.abs() > 120;
        maneuvers.add(Maneuver(
          cum[i],
          right ? (sharp ? 'SHARP_RIGHT' : 'TURN_RIGHT') : (sharp ? 'SHARP_LEFT' : 'TURN_LEFT'),
          tr('Tournez à ${right ? 'droite' : 'gauche'} dans $name.', 'Turn ${right ? 'right' : 'left'} onto $name.'),
        ));
      }
    }
    final length = cum.last;
    maneuvers.add(Maneuver(length, 'ARRIVE', tr('Vous êtes arrivé.', 'You have arrived.')));
    // One simulated jam on the first route, to show the red stretch and alert.
    final jam = label == 'a' && length > 1500;
    return RouteResult(
      label: label,
      points: pts,
      travelTimeSeconds: seconds.round() + (jam ? 150 : 0),
      trafficDelaySeconds: jam ? 150 : 0,
      lengthMeters: length,
      motorwayMeters: motorway,
      hasToll: false,
      maneuvers: maneuvers,
      traffic: jam ? [TrafficSection(length * 0.45, 150, 'JAM', length * 0.55)] : const [],
      speedLimits: limits,
      motorwayRanges: ranges,
    );
  }

  /// Signed turn in degrees at [b] (positive = right).
  static double _turnAngle(LatLon a, LatLon b, LatLon c) {
    double bearing(LatLon p, LatLon q) =>
        math.atan2((q.lon - p.lon) * math.cos(p.lat * math.pi / 180), q.lat - p.lat) * 180 / math.pi;
    var d = bearing(b, c) - bearing(a, b);
    while (d > 180) {
      d -= 360;
    }
    while (d < -180) {
      d += 360;
    }
    return d;
  }
}

/// Minimal binary heap of (priority, node).
class _Heap {
  final _p = <double>[];
  final _v = <int>[];
  bool get isNotEmpty => _p.isNotEmpty;

  void push(double p, int v) {
    _p.add(p);
    _v.add(v);
    var i = _p.length - 1;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (_p[parent] <= _p[i]) break;
      _swap(i, parent);
      i = parent;
    }
  }

  (double, int) pop() {
    final top = (_p[0], _v[0]);
    final lastP = _p.removeLast(), lastV = _v.removeLast();
    if (_p.isNotEmpty) {
      _p[0] = lastP;
      _v[0] = lastV;
      var i = 0;
      while (true) {
        final l = 2 * i + 1, r = l + 1;
        var m = i;
        if (l < _p.length && _p[l] < _p[m]) m = l;
        if (r < _p.length && _p[r] < _p[m]) m = r;
        if (m == i) break;
        _swap(i, m);
        i = m;
      }
    }
    return top;
  }

  void _swap(int a, int b) {
    final tp = _p[a];
    _p[a] = _p[b];
    _p[b] = tp;
    final tv = _v[a];
    _v[a] = _v[b];
    _v[b] = tv;
  }
}
