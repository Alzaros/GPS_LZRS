import 'dart:convert';
import 'dart:math' as math;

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

/// Toll price of a route for a car (class 1).
class TollCost {
  final double euros;

  /// True when a part of it is an estimate per km: operator without open
  /// prices or stations without a known position (outside Nouvelle-Aquitaine).
  final bool estimated;
  const TollCost(this.euros, {this.estimated = false});
}

/// [ranges] in order, those less than [gap] meters apart joined.
List<(double, double)> mergeRanges(List<(double, double)> ranges, {double gap = 2000}) {
  final sorted = [...ranges]..sort((a, b) => a.$1.compareTo(b.$1));
  final out = <(double, double)>[];
  for (final r in sorted) {
    if (out.isNotEmpty && r.$1 - out.last.$2 <= gap) {
      out[out.length - 1] = (out.last.$1, math.max(out.last.$2, r.$2));
    } else {
      out.add(r);
    }
  }
  return out;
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

  /// [networks]: for tests, instead of the bundled files.
  TollSaverService([this._networks]);

  List<TollNetwork>? _networks;

  Future<List<TollNetwork>>? _loading;

  Future<List<TollNetwork>> _load() => _loading ??= _read();

  Future<List<TollNetwork>> _read() async {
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

  /// Where no official price is known: about the average of the official
  /// ones (ASF 0.12 to 0.13, APRR 0.09 to 0.13 EUR/km).
  static const estimatedEurosPerKm = 0.12;

  /// Below this, a toll stretch beyond the last station is not charged: toll
  /// tags on the map rarely stop exactly at the station.
  static const _ignoredMeters = 3000.0;

  /// Sets [RouteResult.toll] if it is not known yet.
  Future<void> price(RouteResult route) async {
    if (route.toll != null) return;
    route.toll = route.hasToll ? costOf(await _load(), route) : const TollCost(0);
  }

  /// Official price between the stations [route] goes through, and an
  /// estimate per km for the toll roads no price is known for.
  static TollCost costOf(List<TollNetwork> networks, RouteResult route) {
    // Without toll sections, the motorways are the likely toll roads.
    final ranges = mergeRanges(route.tollRanges.isEmpty ? route.motorwayRanges : route.tollRanges);
    var euros = 0.0;
    var estimated = ranges.isEmpty;
    for (final (start, end) in ranges) {
      final passed = [for (final n in networks) (n, _stationsOn(n, route, start, end))]
          .where((e) => e.$2.length > 1)
          .toList();
      final (known, unknownMeters) = _fare(passed, start, end, whole: true);
      euros += known + unknownMeters / 1000 * estimatedEurosPerKm;
      if (unknownMeters > 0) estimated = true;
    }
    return TollCost(_round(euros), estimated: estimated);
  }

  /// Official price from [start] to [end], and the meters it does not cover.
  /// The longest priced stretch first, then what is left on both sides.
  static (double, double) _fare(
      List<(TollNetwork, List<(TollStation, double)>)> passed, double start, double end, {bool whole = false}) {
    if (!whole && end - start < _ignoredMeters) return (0, 0);
    (double, double, double)? best; // from, to, price
    for (final (net, all) in passed) {
      final on = all.where((s) => s.$2 >= start - _stationMargin && s.$2 <= end + _stationMargin).toList();
      for (var a = 0; a < on.length - 1; a++) {
        for (var b = on.length - 1; b > a; b--) {
          if (best != null && on[b].$2 - on[a].$2 <= best.$2 - best.$1) break;
          final p = net.price(on[a].$1.index, on[b].$1.index);
          if (p != null) best = (on[a].$2, on[b].$2, p);
        }
      }
    }
    if (best == null) return (0, end - start);
    final before = _fare(passed, start, best.$1), after = _fare(passed, best.$2, end);
    return (best.$3 + before.$1 + after.$1, before.$2 + after.$2);
  }

  /// How far outside the toll stretch its own stations may be: the junction
  /// is at the start of the exit lane, the toll booth after it.
  static const _stationMargin = 1500.0;

  /// Stations of [net] on the toll stretch from [start] to [end], in order.
  static List<(TollStation, double)> _stationsOn(TollNetwork net, RouteResult route, double start, double end) {
    final from = start - _stationMargin, to = end + _stationMargin;
    final line = sliceLine(route.points, route.cumulated, from, to);
    if (line.length < 2) return const [];
    const pad = 0.01; // about 1 km
    final south = line.map((p) => p.lat).reduce(math.min) - pad, north = line.map((p) => p.lat).reduce(math.max) + pad;
    final west = line.map((p) => p.lon).reduce(math.min) - pad, east = line.map((p) => p.lon).reduce(math.max) + pad;
    final out = <(TollStation, double)>[];
    for (final s in net.stations) {
      if (s == null) continue;
      final at = s.position;
      if (at.lat < south || at.lat > north || at.lon < west || at.lon > east) continue;
      final p = projectOnPolyline(at, route.points, cumulated: route.cumulated, from: from, to: to);
      if (p.distanceToLine <= _maxDistanceToRoute) out.add((s, p.alongMeters));
    }
    return out..sort((a, b) => a.$2.compareTo(b.$2));
  }

  /// Best split for [route], or null when none saves at least [minSaving].
  /// With stops, the best one between two of them: the motorway is left there
  /// anyway, so a fare across a stop does not exist.
  Future<TollPlan?> planFor(RouteResult route) async {
    final networks = await _load();
    TollPlan? best;
    for (final leg in route.legs.isEmpty ? [route] : route.legs) {
      final plan = bestPlan(networks, leg);
      if (plan != null && (best == null || plan.saving > best.saving)) best = plan;
    }
    return best;
  }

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
    final passed = _stationsOn(net, route, 0, route.cumulated.last);
    if (passed.length < 3) return null;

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
