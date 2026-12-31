import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../geo.dart';
import 'offline_routing.dart';
import 'routing.dart';

/// What makes a road pretty for Chill (Alban: bends, nature and villages, no
/// endless straight lines). Everything to tune is here.
class ScenicTaste {
  ScenicTaste._();

  /// How much each quality alone makes a road pretty, 0 to 1. They add up:
  /// a winding road through a forest beats either alone.
  static const bends = 1.0;
  static const nature = 0.8;
  static const villages = 0.8;

  /// Degrees of bend per km: nothing below the first value, all of
  /// [bends] from the second one.
  static const fewBends = 40.0, manyBends = 240.0;

  /// A road that keeps its direction within [straightDegrees] for more than
  /// [straightMeters] is an endless straight line: only [straightShare] of
  /// its other qualities is left, even in a forest, and it counts as more
  /// than dull ([straightExtra] on top of 1).
  static const straightDegrees = 12.0, straightMeters = 1000.0, straightShare = 0.25, straightExtra = 0.5;

  /// Share of their qualities that primary roads keep: most are former
  /// nationales, wide and busy (D 150 Niort-Saintes, D 137 to Bordeaux).
  static const primaryShare = 0.5;

  /// Built-up stretches up to this long are villages, longer ones bring
  /// nothing. Towns and suburbs are always dull, parks and quays included.
  static const villageMeters = 1800.0;

  /// What a minute on a fully dull road costs on top of itself, when routes
  /// are compared (within the detour slider): 10 dull minutes are worth 26
  /// pretty ones.
  static const boredom = 1.6;

  /// In a mix with motorway the slider is there to be spent: the mix with the
  /// most pretty km wins, and any other km of small road counts this much.
  static const plainSmallRoad = 0.15;

  /// Successive searches: [boredom] or less as `push`, and how dull a road
  /// never judged is taken to be (`usual`). From prudent to bold: the lower
  /// `usual`, the further the engine goes to try other roads. `speed` (km/h)
  /// is the most the engine counts on: a small road beside a straight main
  /// road is then worth as much.
  static const searches = [
    (push: boredom, usual: 1.0, speed: 75),
    (push: boredom, usual: 0.7, speed: 75),
    (push: boredom, usual: 0.4, speed: 75),
    (push: boredom, usual: 0.0, speed: 75),
  ];

  /// Used when even the most prudent search is too long.
  static const softSearch = (push: 0.7, usual: 1.0, speed: 95);
}

/// Woods, water and buildings of the region (assets/nature_grid.bin.gz, see
/// tool/scenic/build_nature_grid.py for the format).
class NatureGrid {
  final double south, west, cellLat, cellLon;
  final int rows, cols;
  final Uint8List cells;
  const NatureGrid(this.south, this.west, this.cellLat, this.cellLon, this.rows, this.cols, this.cells);

  static Future<NatureGrid?>? _loading;

  /// The grid shipped with the app, or null when it cannot be read: roads
  /// are then judged on their shape only.
  static Future<NatureGrid?> load() => _loading ??= () async {
        try {
          final data = await rootBundle.load('assets/nature_grid.bin.gz');
          return parse(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
        } catch (e) {
          debugPrint('No nature grid: $e');
          return null;
        }
      }();

  static NatureGrid parse(List<int> zipped) {
    final raw = Uint8List.fromList(gzip.decode(zipped));
    final headerEnd = raw.indexOf(10);
    final h = jsonDecode(utf8.decode(raw.sublist(0, headerEnd))) as Map<String, dynamic>;
    double d(String k) => (h[k] as num).toDouble();
    final rows = h['rows'] as int, cols = h['cols'] as int;
    final cells = Uint8List.sublistView(raw, headerEnd + 1);
    if (cells.length != rows * cols) throw const FormatException('nature grid size');
    return NatureGrid(d('south'), d('west'), d('cellLat'), d('cellLon'), rows, cols, cells);
  }

  int _cell(int row, int col) =>
      row < 0 || col < 0 || row >= rows || col >= cols ? 0 : cells[row * cols + col];

  int _houses(LatLon p) =>
      _cell(((p.lat - south) / cellLat).floor(), ((p.lon - west) / cellLon).floor()) >> 5;

  /// True in a town or its suburbs.
  bool townAt(LatLon p) => _houses(p) == 7;

  /// Share of buildings around [p], 0 to 1.
  double builtAt(LatLon p) => math.min(6, _houses(p)) / 6;

  /// Woods or water around [p], 0 to 1. Water counts from the next cells
  /// too: a river is seen from further than its bank.
  double natureAt(LatLon p) {
    final row = ((p.lat - south) / cellLat).floor(), col = ((p.lon - west) / cellLon).floor();
    var water = 0;
    for (var r = row - 1; r <= row + 1; r++) {
      for (var c = col - 1; c <= col + 1; c++) {
        water = math.max(water, (_cell(r, c) >> 3) & 3);
      }
    }
    final trees = (_cell(row, col) & 7) / 7;
    return math.min(1, trees * 1.6 + water / 3);
  }
}

/// How dull a line is, every [step] meters: 0 pretty, 1 dull, more on an
/// endless straight line.
class Scenery {
  static const step = 25.0;
  final List<double> dull;
  const Scenery(this.dull);

  /// 0 to 1, for display. Null for an empty line.
  double? get prettiness => dull.isEmpty ? null : prettyMeters / (dull.length * step);

  double get prettyMeters => dull.fold(0.0, (s, d) => s + math.max(0, 1 - d) * step);

  double get dullMeters => dull.fold(0.0, (s, d) => s + d * step);

  /// Time spent on [r]'s dull parts, in seconds, weighted by how dull they
  /// are. Time and not distance: 10 km of motorway are over sooner than 10
  /// km of straight main road.
  double dullSeconds(RouteResult r) {
    const motorwaySpeed = 110 / 3.6;
    final small = r.lengthMeters - r.motorwayMeters;
    final time = r.travelTimeSeconds - r.trafficDelaySeconds - r.motorwayMeters / motorwaySpeed;
    final smallSpeed = small < 1000 || time <= 0 ? 60 / 3.6 : (small / time).clamp(5.0, motorwaySpeed);
    var sum = 0.0, range = 0;
    final motorways = r.motorwayRanges;
    for (var i = 0; i < dull.length; i++) {
      final at = i * step;
      while (range < motorways.length && motorways[range].$2 <= at) {
        range++;
      }
      final onMotorway = range < motorways.length && motorways[range].$1 <= at;
      sum += dull[i] * step / (onMotorway ? motorwaySpeed : smallSpeed);
    }
    return sum;
  }

  /// Mean dullness between [start] and [end] meters.
  double between(double start, double end) {
    if (dull.isEmpty) return 0;
    final a = (start / step).floor().clamp(0, dull.length - 1);
    final b = (end / step).ceil().clamp(a + 1, dull.length);
    var sum = 0.0;
    for (var i = a; i < b; i++) {
      sum += dull[i];
    }
    return sum / (b - a);
  }

  /// Judges the road drawn by [points]. [major] ranges (motorways,
  /// nationales) are always as dull as an endless straight line, [primary] ones lose part of their charm.
  static Scenery of(List<LatLon> points, List<double> cumulated,
      {NatureGrid? grid, List<(double, double)> major = const [], List<(double, double)> primary = const []}) {
    if (points.length < 2 || cumulated.last < step) return const Scenery([]);
    final n = (cumulated.last / step).floor();
    final at = <LatLon>[];
    for (var k = 0, i = 1; k <= n; k++) {
      final d = k * step;
      while (i < points.length - 1 && cumulated[i] < d) {
        i++;
      }
      final a = points[i - 1], b = points[i];
      final seg = cumulated[i] - cumulated[i - 1];
      final t = seg <= 0 ? 0.0 : ((d - cumulated[i - 1]) / seg).clamp(0.0, 1.0);
      at.add(LatLon(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t));
    }
    // Direction of each step, unrolled so that it never jumps at north, and
    // the bend made there. A turn sharper than 40 degrees in 25 m is a
    // crossing or a roundabout, not a bend.
    final heading = List.filled(n, 0.0), bend = List.filled(n, 0.0);
    for (var k = 0; k < n; k++) {
      final h = bearingDegrees(at[k], at[k + 1]);
      if (k == 0) {
        heading[k] = h;
        continue;
      }
      final turn = (h - heading[k - 1] + 540) % 360 - 180;
      heading[k] = heading[k - 1] + turn;
      if (turn.abs() <= 40) bend[k] = turn.abs();
    }

    final built = [for (var k = 0; k < n; k++) (grid?.builtAt(at[k]) ?? 0) >= 0.25];
    final town = [for (var k = 0; k < n; k++) grid?.townAt(at[k]) ?? false];
    final village = List.filled(n, false);
    for (var k = 0; k < n;) {
      var e = k;
      while (e < n && built[e]) {
        e++;
      }
      if (e > k && (e - k) * step <= ScenicTaste.villageMeters) village.fillRange(k, e, true);
      k = math.max(e, k + 1);
    }

    final half = (ScenicTaste.straightMeters / 2 / step).round();
    var inWindow = 0.0;
    var from = 0, to = 0; // [bend] is summed over [from, to)
    List<bool> within(List<(double, double)> ranges) {
      final out = List.filled(n, false);
      for (final (s, e) in ranges) {
        final a = (s / step).floor().clamp(0, n), b = (e / step).ceil().clamp(0, n);
        if (b > a) out.fillRange(a, b, true);
      }
      return out;
    }

    final majorAt = within(major), primaryAt = within(primary);
    final dull = List.filled(n, 1.0);
    for (var k = 0; k < n; k++) {
      while (to < math.min(n, k + half + 1)) {
        inWindow += built[to] ? 0 : bend[to];
        to++;
      }
      while (from < k - half) {
        inWindow -= built[from] ? 0 : bend[from];
        from++;
      }
      if (majorAt[k]) {
        dull[k] = 1 + ScenicTaste.straightExtra;
        continue;
      }
      if (town[k]) continue;
      final perKm = inWindow / ((to - from) * step / 1000);
      final bends = built[k]
          ? 0.0
          : ((perKm - ScenicTaste.fewBends) / (ScenicTaste.manyBends - ScenicTaste.fewBends)).clamp(0.0, 1.0);
      final nature = grid?.natureAt(at[k]) ?? 0.0;
      var pretty = 1 -
          (1 - ScenicTaste.bends * bends) *
              (1 - ScenicTaste.nature * nature) *
              (1 - (village[k] ? ScenicTaste.villages : 0));
      if (primaryAt[k]) pretty *= ScenicTaste.primaryShare;
      var extra = 0.0;
      if (k >= half && k + half < n && !village[k]) {
        var lo = heading[k], hi = heading[k];
        for (var j = k - half; j <= k + half && hi - lo <= ScenicTaste.straightDegrees; j++) {
          lo = math.min(lo, heading[j]);
          hi = math.max(hi, heading[j]);
        }
        if (hi - lo <= ScenicTaste.straightDegrees) {
          pretty *= ScenicTaste.straightShare;
          extra = ScenicTaste.straightExtra;
        }
      }
      dull[k] = 1 - pretty + extra;
    }
    return Scenery(dull);
  }

  static Scenery ofRoute(RouteResult r, NatureGrid? grid) =>
      of(r.points, r.cumulated, grid: grid, major: r.majorRanges, primary: r.primaryRanges);
}

/// A piece of road that the engine must count as slower than it is.
class DullLine {
  final List<LatLon> points;
  final double dullness;
  const DullLine(this.points, this.dullness);
}

/// What [ScenicFinder] found: routes with their scenery, last search first,
/// and for each the profile that gives it.
class ScenicSearch {
  final Map<RouteResult, EngineProfile> profiles;
  const ScenicSearch(this.profiles);

  List<RouteResult> get routes => profiles.keys.toList();
}

/// Looks for a pretty way with the engine, which knows nothing of scenery:
/// the route it gives is judged, its dull parts are declared slower, and it
/// is asked again until its answer holds no dull part it was not told about.
/// Then again, more boldly (see [ScenicTaste.searches]).
class ScenicFinder {
  final OfflineRouter _engine;
  final NatureGrid? grid;
  final int maxCalls;
  final Duration maxTime;

  /// Engine requests made by the last search.
  int calls = 0;

  ScenicFinder(this._engine, this.grid, {this.maxCalls = 24, this.maxTime = const Duration(seconds: 4)});

  /// Shortest piece judged, and longest line made of pieces about as dull:
  /// the engine takes longer with many lines.
  static const _pieceMeters = 400.0, _lineMeters = 6000.0;

  /// [profile] gives the other rules. [limitSeconds]: legal-speed time the
  /// routes should fit; a search that keeps going over it is given up, unless
  /// [cutLater]: the routes will be cut short, so the prettiest is wanted.
  Future<ScenicSearch> find(LatLon from, LatLon to, EngineProfile profile,
      {required int limitSeconds, double? heading, bool cutLater = false}) async {
    final clock = Stopwatch()..start();
    final judged = <(int, int, int)>{};
    var lines = <DullLine>[], fresh = <DullLine>[];
    final found = <(RouteResult, EngineProfile)>[];
    calls = 0;

    Future<RouteResult?> ask(EngineProfile p) async {
      calls++;
      try {
        return (await _engine.routes(from, to, p, heading: heading, strict: true)).first;
      } on OfflineUnavailable {
        return null;
      }
    }

    /// False when there is no point in a bolder search.
    Future<bool> search(({double push, double usual, int speed}) how) async {
      final base = profile.withTopSpeed(how.speed);
      EngineProfile told() => base.withDull([...lines, ...fresh], how.push, usual: how.usual);
      var tooLong = 0;
      while (calls < maxCalls && clock.elapsed < maxTime) {
        var asked = told();
        var r = await ask(asked);
        if (r == null && fresh.isNotEmpty) {
          fresh = await _recognised(fresh, base);
          asked = told();
          r = await ask(asked);
        }
        lines = [...lines, ...fresh];
        fresh = const [];
        if (r == null) return false;
        r.scenery = Scenery.ofRoute(r, grid);
        found.insert(0, (r, asked));
        fresh = _newLines(r, judged);
        if (!cutLater && r.travelTimeSeconds > limitSeconds && ++tooLong == 2) return false;
        if (fresh.isEmpty) return true;
      }
      return false;
    }

    for (final (i, how) in ScenicTaste.searches.indexed) {
      if (await search(how)) continue;
      if (i == 0 && !cutLater && !found.any((f) => f.$1.travelTimeSeconds <= limitSeconds)) await search(ScenicTaste.softSearch);
      break;
    }
    final kept = distinctRoutes([for (final (r, _) in found) r]);
    return ScenicSearch({
      for (final (r, p) in found)
        if (kept.any((k) => identical(k, r))) r: p,
    });
  }

  /// [lines] without those that the engine does not recognise on its map
  /// (about one in a thousand): it refuses the whole request for one of them.
  /// Found by halves, on a trip of a few hundred meters to be quick.
  Future<List<DullLine>> _recognised(List<DullLine> lines, EngineProfile profile) async {
    if (lines.isEmpty) return lines;
    try {
      await _engine.routes(lines.first.points.first, lines.first.points.last, profile.withDull(lines, 1),
          strict: true, attributes: false);
      return lines;
    } on OfflineUnavailable {
      if (lines.length == 1) return const [];
      final half = lines.length ~/ 2;
      return [
        ...await _recognised(lines.sublist(0, half), profile),
        ...await _recognised(lines.sublist(half), profile),
      ];
    }
  }

  /// Dull pieces of [r] on roads not [judged] yet.
  List<DullLine> _newLines(RouteResult r, Set<(int, int, int)> judged) {
    final points = r.points, along = r.cumulated;
    final out = <DullLine>[];
    // Pieces start and end in the middle of a long enough segment: at a
    // crossing, the engine could take the wrong street for the end point.
    int? start;
    ({int end, double startAt})? previous;
    var known = 0, seen = 0;
    LatLon middle(int i) =>
        LatLon((points[i].lat + points[i + 1].lat) / 2, (points[i].lon + points[i + 1].lon) / 2);
    double middleAt(int i) => (along[i] + along[i + 1]) / 2;
    final keys = <(int, int, int)>[];
    for (var i = 0; i < points.length - 1; i++) {
      if (along[i + 1] - along[i] < 40) continue;
      final m = middle(i);
      final key = (
        (m.lat * 1e5).round(),
        (m.lon * 1e5).round(),
        (bearingDegrees(points[i], points[i + 1]) / 90).round() % 4,
      );
      keys.add(key);
      seen++;
      if (judged.contains(key)) known++;
      final s = start;
      if (s == null) {
        start = i;
        continue;
      }
      if (middleAt(i) - middleAt(s) < _pieceMeters) continue;
      final dullness = r.scenery!.between(middleAt(s), middleAt(i));
      if (known * 2 < seen && dullness >= 0.25) {
        final piece = [middle(s), ...points.sublist(s + 1, i + 1), m];
        final p = previous;
        if (p != null &&
            p.end == s &&
            (out.last.dullness - dullness).abs() < 0.3 &&
            middleAt(i) - p.startAt <= _lineMeters) {
          out.last = DullLine(
              // Without the shared middle: the engine wants its own points only.
              [...out.last.points.take(out.last.points.length - 1), ...piece.skip(1)],
              r.scenery!.between(p.startAt, middleAt(i)));
          previous = (end: i, startAt: p.startAt);
        } else {
          out.add(DullLine(piece, dullness));
          previous = (end: i, startAt: middleAt(s));
        }
      }
      start = i;
      known = judged.contains(key) ? 1 : 0;
      seen = 1;
    }
    judged.addAll(keys);
    return out;
  }
}
