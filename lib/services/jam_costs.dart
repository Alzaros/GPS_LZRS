import 'dart:math' as math;

import '../geo.dart';
import 'offline_routing.dart';
import 'traffic_jams.dart';

/// Turns TomTom's jams into slower roads for our engine, for one calculation.
///
/// TomTom draws its jams on its own map, a few meters away from ours: each
/// one is first placed on the roads the engine knows.
class JamCosts {
  final OfflineRouter _engine;
  final JamCalculation _calculation;
  JamCosts(this._engine, this._calculation);

  /// A second in a jam counts double, as when routes are compared
  /// (`jamAwareSeconds`).
  static const waitWeight = 2.0;

  /// TomTom sometimes gives no delay for a real jam: the least it is worth.
  static const minDelaySeconds = 60;

  /// A closed road costs an hour: never worth it, but a destination inside
  /// the closure can still be reached.
  static const closedSeconds = 3600.0;

  /// Placing a jam takes a few milliseconds each. Those on the route come
  /// first, then the closest to them: that is where a way around goes. The
  /// longest waits first would be only closed roads, hundreds in a region.
  static const maxJams = 60;

  /// The [jams] as slower roads. Null when a jam lying on [route] cannot be
  /// placed: the caller then leaves its streets out instead.
  Future<List<SlowLine>?> of(List<Jam> jams, List<LatLon> route) async {
    final onRoute = {for (final j in jams) if (jamExclusions([j], route, maxPoints: 1).isNotEmpty) j};
    LatLon middle(Jam j) => j.line[j.line.length ~/ 2];
    final around = [for (final j in onRoute) middle(j)];
    final distance = {
      for (final j in jams)
        if (!onRoute.contains(j))
          j: around.fold(double.infinity, (d, p) => math.min(d, distanceMeters(p, middle(j)))),
    };
    final others = distance.keys.toList()..sort((a, b) => distance[a]!.compareTo(distance[b]!));
    final out = <SlowLine>[];
    for (final j in onRoute.followedBy(others.take(math.max(0, maxJams - onRoute.length)))) {
      final line = await (_calculation.placed[j] ??= _place(j));
      if (line != null) {
        out.add(line);
      } else if (onRoute.contains(j)) {
        return null;
      }
    }
    return out;
  }

  /// To call when the engine refused a request with these jams: finds the ones
  /// it does not recognise (about one in 250) and forgets where they were
  /// placed, so that the next [of] goes without them. Searched by halves, on
  /// trips of a few hundred meters to be quick.
  Future<void> dropRefused(EngineProfile profile) async {
    final lines = <Jam, SlowLine>{};
    for (final e in _calculation.placed.entries) {
      final line = await e.value;
      if (line != null) lines[e.key] = line;
    }
    for (final jam in await _refused(lines.entries.toList(), profile)) {
      _calculation.placed[jam] = Future.value();
    }
  }

  Future<List<Jam>> _refused(List<MapEntry<Jam, SlowLine>> lines, EngineProfile profile) async {
    if (lines.isEmpty) return const [];
    final trip = lines.first.value.points;
    try {
      await _engine.routes(trip.first, trip.last, profile.withSlow([for (final l in lines) l.value]),
          strict: true, attributes: false);
      return const [];
    } on OfflineUnavailable {
      if (lines.length == 1) return [lines.single.key];
      final half = lines.length ~/ 2;
      return [
        ...await _refused(lines.sublist(0, half), profile),
        ...await _refused(lines.sublist(half), profile),
      ];
    }
  }

  static double _wait(Jam j) =>
      j.closed ? closedSeconds : waitWeight * math.max(j.delaySeconds, minDelaySeconds);

  Future<SlowLine?> _place(Jam jam) async {
    final roads = await _engine.roadsUnder(jam.line);
    if (roads == null) return null;
    final length = cumulativeDistances(roads.points).last;
    final drawn = cumulativeDistances(jam.line).last;
    // Placed on other roads, or only in part.
    if (length <= 0 || (length - drawn).abs() > drawn * 0.2 + 50) return null;
    final points = insideCrossings(roads.points);
    // The part kept carries the whole wait.
    final seconds = roads.seconds * cumulativeDistances(points).last / length;
    return seconds <= 0 ? null : SlowLine(points, 1 + _wait(jam) / seconds);
  }
}

/// [line] from the middle of its first segment to the middle of its last one,
/// skipping tiny segments: at a crossing, the engine could take the wrong
/// street for an end point and refuse the whole request.
List<LatLon> insideCrossings(List<LatLon> line, {double minSegment = 10}) {
  LatLon at(int i, double share) => LatLon(line[i].lat + (line[i + 1].lat - line[i].lat) * share,
      line[i].lon + (line[i + 1].lon - line[i].lon) * share);
  final long = [
    for (var i = 0; i < line.length - 1; i++)
      if (distanceMeters(line[i], line[i + 1]) >= minSegment) i,
  ];
  if (long.isEmpty) return line;
  final first = long.first, last = long.last;
  if (first == last) return [at(first, 0.25), at(first, 0.75)];
  return [at(first, 0.5), ...line.sublist(first + 1, last + 1), at(last, 0.5)];
}
