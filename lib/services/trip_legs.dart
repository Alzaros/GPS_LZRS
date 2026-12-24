import 'dart:math' as math;

import '../geo.dart';
import '../i18n.dart';
import 'geocoding.dart';
import 'mixed_route.dart';
import 'routing.dart';
import 'scenic.dart';
import 'signals.dart';
import 'tolls.dart';

/// Most stops between the start and the destination.
const maxStops = 2;

/// The [legs] of a trip as one route going through [stops], one between each
/// leg and the next. Every leg keeps its own figures (toll, traffic) in
/// [RouteResult.legs].
RouteResult joinTrip(List<RouteResult> legs, List<Place> stops) {
  assert(legs.length == stops.length + 1);
  if (stops.isEmpty) return legs.single;
  var out = legs.first.copy(); // copies: forecast times, before the driver's pace
  final stopMeters = <double>[];
  for (final (i, stop) in stops.indexed) {
    final at = out.cumulated.last;
    stopMeters.add(at);
    out = joinRoutes(out, legs[i + 1].copy(),
        between: Maneuver(at, 'WAYPOINT', tr('Étape : ${stop.name}', 'Stop: ${stop.name}'),
            seconds: out.forecastSeconds.toDouble()));
  }
  out
    ..legs = legs
    ..stops = stops
    ..stopMeters = stopMeters
    ..ownEngine = legs.every((l) => l.ownEngine)
    ..liveTraffic = legs.every((l) => l.liveTraffic)
    ..trafficIssue = legs.map((l) => l.trafficIssue).nonNulls.firstOrNull;
  // Each leg already carries the driver's pace.
  out.keepPaceOf(legs);
  if (legs.every((l) => l.toll != null)) {
    out.toll = TollCost(legs.fold(0.0, (s, l) => s + l.toll!.euros), estimated: legs.any((l) => l.toll!.estimated));
  }
  if (legs.every((l) => l.controls != null)) {
    out.controls = ControlCount(legs.fold(0, (s, l) => s + l.controls!.signals), legs.fold(0, (s, l) => s + l.controls!.stops));
  }
  if (legs.every((l) => l.scenery != null)) {
    out.scenery = Scenery([for (final l in legs) ...l.scenery!.dull]);
  }
  return out;
}

/// One plan for the whole trip from the plan of each leg: the best of each,
/// then the same with one leg changed for one of its other choices.
RoutePlan joinPlans(List<RoutePlan> plans, List<Place> stops) {
  if (stops.isEmpty) return plans.single;
  final best = [for (final p in plans) p.chosen];
  final chosen = joinTrip(best, stops);
  final fastest = plans.every((p) => identical(p.chosen, p.fastest))
      ? chosen
      : joinTrip([for (final p in plans) p.fastest], stops);
  final others = <RouteResult>[];
  final most = plans.map((p) => p.alternatives.length).reduce(math.max);
  for (var k = 0; k < math.min(2, most); k++) {
    for (final (i, p) in plans.indexed) {
      if (k < p.alternatives.length) others.add(joinTrip([...best]..[i] = p.alternatives[k], stops));
    }
  }
  return RoutePlan(chosen, fastest, others);
}

/// Whether the car has reached the stop [route] passes at [stopMeters].
/// Parking on the other side of the street or in the car park next to it
/// counts. [parked]: it has not moved for minutes.
bool stopReached(LatLon car, RouteResult route, double stopMeters, double along, {double? speedKmh, bool parked = false}) {
  final left = stopMeters - along;
  if (left < 30) return true;
  final i = route.cumulated.indexWhere((m) => m >= stopMeters);
  final distance = distanceMeters(car, route.points[i < 0 ? route.points.length - 1 : i]);
  if (parked) return distance < 400;
  return left < 500 && distance < ((speedKmh ?? 99) < 10 ? 150 : 40);
}
