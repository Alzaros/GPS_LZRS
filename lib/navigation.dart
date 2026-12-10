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

  static GuidanceState compute(LatLon position, RouteResult route) {
    final proj = projectOnPolyline(position, route.points);
    final total = route.cumulated.isEmpty ? 0.0 : route.cumulated.last;
    Maneuver? next;
    for (final m in route.maneuvers) {
      // Small margin so we don't skip the maneuver currently being made.
      if (m.offsetMeters > proj.alongMeters + 5) {
        next = m;
        break;
      }
    }
    return GuidanceState(
      next: next,
      distanceToNext: next == null ? total - proj.alongMeters : next.offsetMeters - proj.alongMeters,
      remainingMeters: (total - proj.alongMeters).clamp(0, double.infinity).toDouble(),
      distanceToRoute: proj.distanceToLine,
      alongMeters: proj.alongMeters,
    );
  }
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
