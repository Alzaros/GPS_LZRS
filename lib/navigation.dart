import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'geo.dart';
import 'i18n.dart';
import 'services/routing.dart';

/// Guidance state computed from the position and the route.
class GuidanceState {
  final Maneuver? next;
  final double distanceToNext;
  final double remainingMeters;
  final double distanceToRoute;
  final double alongMeters;
  const GuidanceState({
    required this.next,
    required this.distanceToNext,
    required this.remainingMeters,
    required this.distanceToRoute,
    required this.alongMeters,
  });

  /// [lastAlong]: where the car was on this same route at the previous fix.
  /// [until]: the next stop, in meters. The way beyond it does not count yet:
  /// crossing it must not skip the stop.
  static GuidanceState compute(LatLon position, RouteResult route, {double? lastAlong, double until = double.infinity}) {
    final proj = _locate(position, route, lastAlong, until);
    final total = route.cumulated.isEmpty ? 0.0 : route.cumulated.last;
    Maneuver? next;
    var nextAt = total;
    for (var i = 0; i < route.maneuvers.length; i++) {
      final m = route.maneuvers[i];
      // Small margin so we don't skip the maneuver currently being made.
      if (m.offsetMeters > proj.alongMeters + 5) {
        next = m;
        nextAt = m.offsetMeters;
        break;
      }
      // Inside a roundabout, its exit is what comes next, unless another
      // instruction starts before it.
      final exit = m.exitMeters;
      final following = i + 1 < route.maneuvers.length ? route.maneuvers[i + 1].offsetMeters : total;
      if (exit != null && exit > proj.alongMeters && following >= exit) {
        next = m;
        nextAt = exit;
        break;
      }
    }
    return GuidanceState(
      next: next,
      distanceToNext: nextAt - proj.alongMeters,
      remainingMeters: (total - proj.alongMeters).clamp(0, double.infinity).toDouble(),
      distanceToRoute: proj.distanceToLine,
      alongMeters: proj.alongMeters,
    );
  }
}

/// Where the car is on [route]. When the route passes twice at the same
/// place (loop, way back on the same road), the passage that follows
/// [lastAlong] wins, unless another part is clearly closer (GPS lost in a
/// tunnel, shortcut).
Projection _locate(LatLon position, RouteResult route, double? lastAlong, double until) {
  // Without the segment that starts at the stop itself.
  final end = until - 0.01;
  final nearest = projectOnPolyline(position, route.points, cumulated: route.cumulated, to: end);
  if (lastAlong == null) return nearest;
  final next = projectOnPolyline(position, route.points,
      cumulated: route.cumulated, from: lastAlong - 100, to: math.min(lastAlong + 300, end));
  return next.distanceToLine <= nearest.distanceToLine + 20 ? next : nearest;
}

/// Banner arrow for a TomTom maneuver type.
IconData maneuverIcon(String? maneuver) {
  switch (maneuver) {
    case 'TURN_LEFT':
      return Icons.turn_left;
    case 'TURN_RIGHT':
      return Icons.turn_right;
    case 'BEAR_LEFT':
    case 'KEEP_LEFT':
    case 'MOTORWAY_EXIT_LEFT':
      return Icons.turn_slight_left;
    case 'BEAR_RIGHT':
    case 'KEEP_RIGHT':
    case 'MOTORWAY_EXIT_RIGHT':
    case 'TAKE_EXIT': // exits are on the right in France
      return Icons.turn_slight_right;
    case 'SHARP_LEFT':
      return Icons.turn_sharp_left;
    case 'SHARP_RIGHT':
      return Icons.turn_sharp_right;
    case 'MAKE_UTURN':
    case 'TRY_MAKE_UTURN':
      return Icons.u_turn_left;
    case 'ROUNDABOUT_LEFT':
    case 'ROUNDABOUT_BACK':
      return Icons.roundabout_left;
    case 'ROUNDABOUT_RIGHT':
    case 'ROUNDABOUT_CROSS':
      return Icons.roundabout_right;
    case 'WAYPOINT':
      return Icons.location_on;
    case 'ARRIVE':
    case 'ARRIVE_LEFT':
    case 'ARRIVE_RIGHT':
      return Icons.flag;
    default:
      return Icons.straight;
  }
}

String trafficLabel(String kind) {
  switch (kind) {
    case 'ROAD_WORK':
      return tr('Travaux', 'Road works');
    case 'ROAD_CLOSURE':
      return tr('Route fermée', 'Road closed');
    case 'ACCIDENT':
      return tr('Accident', 'Accident');
    default:
      return tr('Bouchon', 'Traffic jam');
  }
}
