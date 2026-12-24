import 'dart:math' as math;

import '../geo.dart';
import 'routing.dart';

/// What a trip is worth to the driver: time, waiting in jams and toll money
/// on one scale (seconds). Every threshold of Rapide and of the offers made
/// while driving is in this file.

/// 1 EUR of toll weighs as much as this many seconds of driving. Paying
/// 4 EUR more must save 8 min; losing 2 min to save 4 EUR is a good deal.
const secondsPerEuro = 120;

/// A change of route is offered only when it gains this share of the whole
/// trip (2 h: 6 min), and never for less than [minGainSeconds].
const minGainShare = 0.05;
const minGainSeconds = 120;

/// Longest time lost to pay less toll, as a share of the trip: without it,
/// Bordeaux-Pau (1 h 57) would lose 49 min to save 31 EUR.
const maxTollLossShare = 0.15;

/// The same in seconds, for a trip of [tripSeconds].
int maxTollLoss(int tripSeconds) => (tripSeconds * maxTollLossShare).round();

/// Toll differences below this are noise (rounding, per-km estimates).
const _sameTollEuros = 0.5;

/// New roads allowed in a change offered while driving: this share of what
/// is left of the trip, at least [_minNewRoads] and at most [_maxNewRoads].
/// Going round a motorway jam takes 40 to 50 km where exits are far apart
/// (A10 between Saintes and Mirambeau).
const _newRoadsShare = 1 / 3;
const _minNewRoads = 5000.0;
const _maxNewRoads = 60000.0;

/// Travel time where every minute stuck in traffic counts double: Alban
/// would rather drive 10 more minutes on empty small roads than wait 10
/// minutes in a jam.
int jamAwareSeconds(RouteResult r) => r.travelTimeSeconds + r.trafficDelaySeconds;

/// [jamAwareSeconds] plus the toll, when the driver wants it counted.
int driveCost(RouteResult r, {required bool tollAware}) =>
    jamAwareSeconds(r) + (tollAware ? ((r.toll?.euros ?? 0) * secondsPerEuro).round() : 0);

/// [routes] without those that lose more than [maxTollLoss] on the
/// best one regardless of tolls.
List<RouteResult> withinTollLoss(List<RouteResult> routes) {
  if (routes.isEmpty) return routes;
  final best = routes.reduce((a, b) => jamAwareSeconds(b) < jamAwareSeconds(a) ? b : a);
  return routes.where((r) => r.travelTimeSeconds - best.travelTimeSeconds <= maxTollLoss(best.travelTimeSeconds)).toList();
}

/// Smallest gain worth an offer on a trip of [tripSeconds].
int gainThreshold(int tripSeconds) => math.max(minGainSeconds, (tripSeconds * minGainShare).round());

/// Toll paid on top with [other] (negative when it is cheaper).
double extraToll(RouteResult current, RouteResult other) {
  final d = (other.toll?.euros ?? 0) - (current.toll?.euros ?? 0);
  return d.abs() < _sameTollEuros ? 0 : d;
}

/// Meters of [other] that are not on the roads of [current].
double newRoadMeters(RouteResult current, RouteResult other) {
  const step = 200.0, near = 40.0;
  var off = 0, count = 0;
  var nextAt = 0.0, last = 0.0; // last: where [other] was found on [current]
  for (var i = 0; i < other.points.length; i++) {
    if (other.cumulated[i] < nextAt) continue;
    nextAt = other.cumulated[i] + step;
    count++;
    // Most often a little further on the same road: the whole line is only
    // searched when it is not.
    final next = projectOnPolyline(other.points[i], current.points,
        cumulated: current.cumulated, from: last - 1000, to: last + 1000);
    if (next.distanceToLine <= near) {
      last = next.alongMeters;
      continue;
    }
    final any = projectOnPolyline(other.points[i], current.points, cumulated: current.cumulated);
    if (any.distanceToLine > near) {
      off++;
    } else {
      last = any.alongMeters;
    }
  }
  return count == 0 ? double.infinity : other.lengthMeters * off / count;
}

/// True when [other] follows the same roads as [current] nearly all along: a
/// detour of 1 km counts as another way, even on a trip of 200 km.
bool sameRoads(RouteResult current, RouteResult other) =>
    newRoadMeters(current, other) <= math.min(500, other.lengthMeters * 0.03) &&
    (current.lengthMeters - other.lengthMeters).abs() <= current.lengthMeters * 0.05 + 300;

/// True when [other] is [current] with a small change, not another trip.
bool isSmallChange(RouteResult current, RouteResult other) =>
    newRoadMeters(current, other) <=
    (current.lengthMeters * _newRoadsShare).clamp(_minNewRoads, _maxNewRoads);

/// While driving: whether [other] deserves to be offered instead of the rest
/// of the [current] route. Both must carry live times: comparing with the
/// time planned before a jam appeared would make every detour look slower.
///
/// [tripSeconds] is the length of the whole trip, for [gainThreshold]. With
/// [tollAware], a dearer route must also save enough time for its price, and
/// the money saved by a cheaper one counts as a gain.
bool worthOffering(RouteResult current, RouteResult other, {int tripSeconds = 0, bool tollAware = false}) {
  if (!current.liveTraffic || !other.liveTraffic || sameRoads(current, other)) return false;
  var gain = current.travelTimeSeconds - other.travelTimeSeconds;
  // Alban would rather drive a little longer than wait in a jam.
  if (gain >= -600 && current.trafficDelaySeconds - other.trafficDelaySeconds >= 180) {
    gain = jamAwareSeconds(current) - jamAwareSeconds(other);
  }
  final threshold = gainThreshold(tripSeconds);
  final toll = tollAware ? (extraToll(current, other) * secondsPerEuro).round() : 0;
  if (toll < 0 && other.travelTimeSeconds - current.travelTimeSeconds >
          maxTollLoss(math.max(tripSeconds, current.travelTimeSeconds))) {
    return false;
  }
  return toll > 0 ? gain >= math.max(threshold, toll) : gain - toll >= threshold;
}

/// The best of [candidates] to offer while driving, or null. Only small
/// changes are offered, unless the road ahead is closed.
RouteResult? pickOffer(RouteResult current, List<RouteResult> candidates,
    {required int tripSeconds, required bool tollAware}) {
  final closed = current.traffic.any((t) => t.kind == 'ROAD_CLOSURE');
  RouteResult? best;
  for (final r in candidates) {
    if (!worthOffering(current, r, tripSeconds: tripSeconds, tollAware: tollAware)) continue;
    if (!closed && !isSmallChange(current, r)) continue;
    if (best == null || driveCost(r, tollAware: tollAware) < driveCost(best, tollAware: tollAware)) best = r;
  }
  return best;
}
