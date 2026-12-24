import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../geo.dart';
import 'routing.dart';

/// The driver's own pace: how long they really take compared with the live
/// forecast, learned on the phone from their trips, and used to correct the
/// travel times (see [RouteResult.applyPace]).
///
/// Only one ratio and a driving time per kind of road are stored: no place,
/// no date, no route, and no TomTom time.

/// Kinds of road learned separately.
enum RoadKind {
  /// Limit up to 50 km/h.
  town,
  country,

  /// Motorways and roads limited to 110 km/h or more.
  motorway;

  static RoadKind? of({required bool motorway, required int? limitKmh}) {
    if (motorway || (limitKmh ?? 0) >= 110) return RoadKind.motorway;
    if (limitKmh == null) return null; // unknown: neither learned nor corrected
    return limitKmh <= 50 ? RoadKind.town : RoadKind.country;
  }
}

/// Real and forecast seconds measured on one kind of road.
typedef Measured = ({double real, double forecast});

class PaceStat {
  /// Real time / forecast time.
  final double ratio;

  /// Driving time it was learned from.
  final double seconds;
  const PaceStat([this.ratio = 1, this.seconds = 0]);
}

class DrivingPace {
  /// The pace in use, loaded at startup.
  static DrivingPace current = DrivingPace();

  static const _key = 'driving_pace_v1';
  static const _enabledKey = 'driving_pace_enabled';

  /// "As forecast" counts for this much driving, so that a first short trip
  /// moves the times only a little.
  static const priorSeconds = 1800.0;

  /// Older driving fades: at most this much weighs against a new trip.
  static const memorySeconds = 10 * 3600.0;

  /// Less than this on a kind of road says nothing.
  static const minSeconds = 120.0;

  final Map<RoadKind, PaceStat> stats;
  bool enabled;
  DrivingPace({Map<RoadKind, PaceStat>? stats, this.enabled = true}) : stats = {...?stats};

  PaceStat stat(RoadKind kind) => stats[kind] ?? const PaceStat();

  double get learnedSeconds => stats.values.fold(0, (s, e) => s + e.seconds);

  /// What a forecast on [kind] is multiplied by. Bounded: a measuring error
  /// must not make the times absurd.
  double factor(RoadKind kind) => enabled ? stat(kind).ratio.clamp(0.8, 1.4).toDouble() : 1;

  void learn(Map<RoadKind, Measured> measured) {
    if (!enabled) return;
    measured.forEach((kind, m) {
      if (m.forecast < minSeconds) return;
      final old = stat(kind);
      final weight = priorSeconds + math.min(old.seconds, memorySeconds);
      final ratio = (m.real / m.forecast).clamp(0.7, 1.5);
      stats[kind] = PaceStat(
        (old.ratio * weight + ratio * m.forecast) / (weight + m.forecast),
        old.seconds + m.real,
      );
    });
  }

  static Future<DrivingPace> load() async {
    final prefs = await SharedPreferences.getInstance();
    final pace = DrivingPace(enabled: prefs.getBool(_enabledKey) ?? true);
    try {
      final saved = jsonDecode(prefs.getString(_key) ?? '{}') as Map<String, dynamic>;
      for (final kind in RoadKind.values) {
        final s = saved[kind.name] as Map<String, dynamic>?;
        if (s == null) continue;
        pace.stats[kind] = PaceStat((s['ratio'] as num).toDouble(), (s['seconds'] as num).toDouble());
      }
    } catch (_) {
      pace.stats.clear(); // unreadable: learn again
    }
    return pace;
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, enabled);
    await prefs.setString(
      _key,
      jsonEncode({
        for (final e in stats.entries) e.key.name: {'ratio': e.value.ratio, 'seconds': e.value.seconds},
      }),
    );
  }
}

/// A stretch of a route on one kind of road, with its share of the forecast.
class TimePiece {
  final double start;
  final double end;
  final double seconds;
  final RoadKind? kind;

  /// In a reported jam: waiting is not the driver's pace.
  final bool jammed;

  /// Time at the legal speed limit: a fast driver's correction stops there.
  final double legalSeconds;
  const TimePiece(this.start, this.end, this.seconds, this.kind, this.jammed, this.legalSeconds);

  double secondsWith(DrivingPace? pace) {
    final kind = this.kind;
    if (pace == null || kind == null || jammed) return seconds;
    return math.max(seconds * pace.factor(kind), math.min(seconds, legalSeconds));
  }
}

/// Where the forecast time of a route is spent. TomTom gives the time at each
/// instruction; between two of them it is shared out by speed limit, with the
/// delay of a jam put on the jam.
class TimeProfile {
  final List<TimePiece> pieces;
  const TimeProfile(this.pieces);

  /// Driving seconds from [from] to [to] meters, corrected by [pace] if any.
  double between(double from, double to, [DrivingPace? pace]) {
    var sum = 0.0;
    for (final p in pieces) {
      final share = _share(p, from, to);
      if (share > 0) sum += p.secondsWith(pace) * share;
    }
    return sum;
  }

  static double _share(TimePiece p, double from, double to) =>
      ((math.min(to, p.end) - math.max(from, p.start)) / (p.end - p.start)).clamp(0.0, 1.0).toDouble();

  factory TimeProfile.of(RouteResult r) {
    final total = r.cumulated.isEmpty ? 0.0 : r.cumulated.last;
    if (total <= 0) return const TimeProfile([]);
    final forecast = r.forecastSeconds.toDouble();
    final marks = _marks(r, total, forecast);
    final jams = [
      for (final t in r.traffic)
        if (t.delaySeconds > 0 && t.endMeters != null && t.endMeters! > t.startMeters)
          (start: t.startMeters, end: t.endMeters!, delay: t.delaySeconds.toDouble()),
    ];
    final cuts = <double>{
      for (final m in marks) m.$1,
      for (final l in r.speedLimits) ...[l.startMeters, l.endMeters],
      for (final m in r.motorwayRanges) ...[m.$1, m.$2],
      for (final j in jams) ...[j.start, j.end],
    }.where((d) => d >= 0 && d <= total).toList()
      ..sort();

    final pieces = <TimePiece>[];
    var c = 0;
    for (var i = 1; i < marks.length; i++) {
      final (_, before) = marks[i - 1];
      final (until, after) = marks[i];
      final part = <({double start, double end, double legal, double delay, RoadKind? kind, bool jammed})>[];
      while (c + 1 < cuts.length && cuts[c + 1] <= until) {
        final start = cuts[c], end = cuts[c + 1], mid = (start + end) / 2;
        c++;
        final limit = r.speedLimitAt(mid);
        final motorway = r.isMotorwayAt(mid);
        var delay = 0.0;
        var jammed = false;
        for (final j in jams) {
          if (mid < j.start || mid > j.end) continue;
          jammed = true;
          delay += j.delay * (end - start) / (j.end - j.start);
        }
        part.add((
          start: start,
          end: end,
          legal: (end - start) * 3.6 / (limit ?? (motorway ? 130 : 70)),
          delay: delay,
          kind: RoadKind.of(motorway: motorway, limitKmh: limit),
          jammed: jammed,
        ));
      }
      final seconds = after - before;
      final legal = part.fold(0.0, (s, p) => s + p.legal);
      final delay = part.fold(0.0, (s, p) => s + p.delay);
      if (legal <= 0) continue;
      // Reported delays may exceed the time given: some driving time is kept.
      final waiting = math.min(delay, seconds * 0.8);
      for (final p in part) {
        pieces.add(TimePiece(
          p.start,
          p.end,
          (seconds - waiting) * p.legal / legal + (delay > 0 ? waiting * p.delay / delay : 0),
          p.kind,
          p.jammed,
          p.legal,
        ));
      }
    }
    return TimeProfile(pieces);
  }

  /// (meters, seconds) known along the route, from its start to its end.
  static List<(double, double)> _marks(RouteResult r, double total, double forecast) {
    final timed = [
      for (final m in r.maneuvers)
        if (m.seconds != null) (m.offsetMeters, m.seconds!),
    ];
    // Instructions of our engine on a TomTom time: same shape, other total.
    final scale = timed.isNotEmpty && timed.last.$1 >= total - 50 && timed.last.$2 > 0
        ? forecast / timed.last.$2
        : 1.0;
    final marks = <(double, double)>[(0, 0)];
    for (final (at, seconds) in timed) {
      final t = seconds * scale;
      if (at >= total - 50 || t >= forecast) break;
      if (at - marks.last.$1 >= 1 && t > marks.last.$2) marks.add((at, t));
    }
    return marks..add((total, forecast));
  }
}

/// Measures a trip while it is driven: real time against the live forecast,
/// by kind of road. Jams, breaks and drives off the route do not count.
class PaceRecorder {
  /// Measured in steps of this length: long enough to hide the GPS noise and
  /// to see a parked car (the GPS sends nothing while it stands still).
  static const stepMeters = 200.0;

  /// A step this much longer than forecast is a break, not driving.
  static const breakSeconds = 180.0;
  static const _onRouteMeters = 50.0;

  final Map<RoadKind, Measured> _measured = {};

  RouteResult? _route;
  LatLon? _position;
  DateTime? _time;
  double _along = 0;

  // Current step.
  double _meters = 0;
  double _seconds = 0;
  bool _jammed = false;
  final Map<RoadKind?, double> _forecast = {};

  double get measuredSeconds => _measured.values.fold(0, (s, m) => s + m.real);

  /// What was measured since the last call.
  Map<RoadKind, Measured> take() {
    final out = Map.of(_measured);
    _measured.clear();
    return out;
  }

  /// End of the trip.
  void stop() {
    _route = null;
    _clearStep();
  }

  /// One GPS fix, [along] meters from the start of [route].
  void add(LatLon position, DateTime time, RouteResult route,
      {required double along, required double distanceToRoute, double? speedKmh}) {
    if (!route.liveTraffic || distanceToRoute > _onRouteMeters) return stop();
    final last = _time;
    if (_route == null) {
      // The clock starts when the car does, not when "Start" is tapped.
      if ((speedKmh ?? 0) < 10) return;
      _restart(position, time, route, along);
      return;
    }
    final seconds = time.difference(last!).inMilliseconds / 1000;
    if (seconds <= 0) return;
    if (!identical(route, _route)) {
      // Traffic refresh or detour: the step goes on, on the new route.
      final p = projectOnPolyline(_position!, route.points, cumulated: route.cumulated, to: along + 100);
      if (p.distanceToLine > _onRouteMeters) return _restart(position, time, route, along);
      _along = p.alongMeters;
      _route = route;
    }
    final meters = along - _along;
    if (meters < -100 || meters > seconds * 60 + 100) return _restart(position, time, route, along);

    _measure(route.profile, _along, along);
    _meters += meters;
    _seconds += seconds;
    _position = position;
    _time = time;
    _along = along;
    if (_meters >= stepMeters) _endStep();
  }

  void _measure(TimeProfile profile, double from, double to) {
    final sign = to >= from ? 1 : -1; // GPS noise can go back a little
    final a = math.min(from, to), b = math.max(from, to);
    for (final p in profile.pieces) {
      if (p.end <= a || p.start >= b) continue;
      if (p.jammed) _jammed = true;
      _forecast[p.kind] = (_forecast[p.kind] ?? 0) + sign * p.seconds * TimeProfile._share(p, a, b);
    }
  }

  void _endStep() {
    final total = _forecast.values.fold(0.0, (s, v) => s + v);
    if (!_jammed && total > 0 && _seconds - total <= breakSeconds) {
      _forecast.forEach((kind, forecast) {
        if (kind == null || forecast <= 0) return;
        final m = _measured[kind] ?? (real: 0.0, forecast: 0.0);
        _measured[kind] = (real: m.real + _seconds * forecast / total, forecast: m.forecast + forecast);
      });
    }
    _clearStep();
  }

  void _restart(LatLon position, DateTime time, RouteResult route, double along) {
    _clearStep();
    _route = route;
    _position = position;
    _time = time;
    _along = along;
  }

  void _clearStep() {
    _meters = 0;
    _seconds = 0;
    _jammed = false;
    _forecast.clear();
  }
}
