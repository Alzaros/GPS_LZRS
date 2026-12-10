import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../geo.dart';
import 'routing.dart';

/// A toll station with known coordinates.
class TollStation {
  final int index;
  final String name;
  final String kind;
  final LatLon position;
  const TollStation(this.index, this.name, this.kind, this.position);
}

class TollNetwork {
  final String id;
  final bool symmetric;
  final List<TollStation?> stations;
  final Map<int, double> _prices; // key = entry * 100000 + exit

  TollNetwork(this.id, this.symmetric, this.stations, this._prices);

  double? price(int entry, int exit) =>
      _prices[entry * 100000 + exit] ?? (symmetric ? _prices[exit * 100000 + entry] : null);

  factory TollNetwork.fromJson(Map<String, dynamic> j) {
    final stations = <TollStation?>[];
    final list = j['stations'] as List;
    for (var i = 0; i < list.length; i++) {
      final s = list[i] as Map<String, dynamic>;
      final lat = (s['lat'] as num?)?.toDouble();
      final lon = (s['lon'] as num?)?.toDouble();
      final ok = lat != null && lon != null && (s['match'] as String? ?? 'none') != 'none';
      stations.add(ok
          ? TollStation(i, s['name'] as String, s['kind'] as String? ?? 'exit', LatLon(lat, lon))
          : null);
    }
    final prices = <int, double>{};
    for (final t in j['tolls'] as List) {
      final row = t as List;
      prices[(row[0] as num).toInt() * 100000 + (row[1] as num).toInt()] = (row[2] as num).toDouble();
    }
    return TollNetwork(j['id'] as String, j['symmetric'] as bool? ?? false, stations, prices);
  }
}

/// One suggested split: leave the motorway at [exitAt], pay, take a new
/// ticket and get back on at the same interchange.
class TollPlan {
  final double fullPrice;
  final double splitPrice;
  final List<TollStation> stops; // where to exit and re-enter, in road order
  final List<double> stopAlongMeters;
  final TollStation entry;
  final TollStation exit;
  const TollPlan(this.fullPrice, this.splitPrice, this.stops, this.stopAlongMeters, this.entry, this.exit);

  double get saving => fullPrice - splitPrice;

  /// Estimated extra time: per stop, slowing down on the ramp, paying,
  /// taking a new ticket and merging back (about 4 min).
  int get extraSeconds => stops.length * TollSaverService.secondsPerStop;
}

/// "Péage malin": finds where to leave and re-enter the motorway to pay
/// less, from the official class-1 tariffs (assets/tolls).
class TollSaverService {
  static const maxStops = 3;
  static const minSaving = 2.0;
  static const secondsPerStop = 240;
  static const _maxDistanceToRoute = 250.0; // m

  List<TollNetwork>? _networks;

  Future<List<TollNetwork>> _load() async {
    if (_networks != null) return _networks!;
    final out = <TollNetwork>[];
    for (final f in ['asf_class1.json', 'aprr_class1.json', 'area_class1.json']) {
      try {
        final j = jsonDecode(await rootBundle.loadString('assets/tolls/$f')) as Map<String, dynamic>;
        for (final n in j['networks'] as List) {
          out.add(TollNetwork.fromJson(n as Map<String, dynamic>));
        }
      } catch (_) {
        // missing file: that operator is simply not covered
      }
    }
    return _networks = out;
  }

  /// Best split for [route], or null when none saves at least [minSaving].
  Future<TollPlan?> planFor(RouteResult route) async => bestPlan(await _load(), route);

  static TollPlan? bestPlan(List<TollNetwork> networks, RouteResult route) {
    TollPlan? best;
    for (final net in networks) {
      final plan = _planOnNetwork(net, route);
      if (plan != null && (best == null || plan.saving > best.saving)) best = plan;
    }
    return best;
  }

  static TollPlan? _planOnNetwork(TollNetwork net, RouteResult route) {
    // Stations the route passes by, in road order.
    final passed = <(TollStation, double)>[];
    for (final s in net.stations) {
      if (s == null) continue;
      final p = projectOnPolyline(s.position, route.points);
      if (p.distanceToLine <= _maxDistanceToRoute) passed.add((s, p.alongMeters));
    }
    if (passed.length < 3) return null;
    passed.sort((a, b) => a.$2.compareTo(b.$2));

    // Entry and exit: the first and last stations with a tariff between them.
    for (var a = 0; a < passed.length - 2; a++) {
      for (var b = passed.length - 1; b > a + 1; b--) {
        final full = net.price(passed[a].$1.index, passed[b].$1.index);
        if (full == null) continue;
        return _cheapestSplit(net, passed.sublist(a, b + 1), full);
      }
    }
    return null;
  }

  /// Dynamic programming over the stations in order: cheapest way from the
  /// entry to each station with k intermediate stops (k <= maxStops).
  static TollPlan? _cheapestSplit(TollNetwork net, List<(TollStation, double)> seq, double full) {
    final n = seq.length;
    const inf = double.infinity;
    final cost = List.generate(maxStops + 2, (_) => List.filled(n, inf));
    final from = List.generate(maxStops + 2, (_) => List.filled(n, -1));
    cost[0][0] = 0;
    for (var k = 0; k <= maxStops; k++) {
      for (var i = 0; i < n; i++) {
        if (cost[k][i] == inf) continue;
        for (var j = i + 1; j < n; j++) {
          final p = net.price(seq[i].$1.index, seq[j].$1.index);
          if (p == null) continue;
          final stops = (j == n - 1) ? k : k + 1;
          if (stops > maxStops) continue;
          final c = cost[k][i] + p;
          if (c < cost[stops][j]) {
            cost[stops][j] = c;
            from[stops][j] = i * 10 + k;
          }
        }
      }
    }
    var bestK = 0;
    for (var k = 1; k <= maxStops; k++) {
      if (cost[k][n - 1] < cost[bestK][n - 1] - 0.001) bestK = k;
    }
    final split = cost[bestK][n - 1];
    if (bestK == 0 || full - split < minSaving) return null;
    // Walk back to list the intermediate stops.
    final stops = <TollStation>[];
    final along = <double>[];
    var j = n - 1, k = bestK;
    while (from[k][j] >= 0) {
      final prev = from[k][j];
      final i = prev ~/ 10, pk = prev % 10;
      if (i != 0) {
        stops.insert(0, seq[i].$1);
        along.insert(0, seq[i].$2);
      }
      j = i;
      k = pk;
      if (i == 0) break;
    }
    return TollPlan(full, _round(split), stops, along, seq.first.$1, seq.last.$1);
  }

  static double _round(double v) => (v * 100).round() / 100;
}
