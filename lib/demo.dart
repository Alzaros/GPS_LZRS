import 'dart:convert';
import 'dart:math' as math;

import 'demo_roads.dart';
import 'geo.dart';
import 'i18n.dart';
import 'services/danger_zones.dart';
import 'services/geocoding.dart';
import 'services/routing.dart';

/// Demo mode for the web preview (`--dart-define=DEMO=true`).
///
/// The preview checks the interface only: no network, no TomTom key, no GPS.
/// Positions, search results and routes are simulated, the car drives along
/// the route by itself, and the map has no streets (the preview host cannot
/// load map tiles).
class Demo {
  Demo._();

  static const enabled = bool.fromEnvironment('DEMO');

  /// Starting point: Bordeaux, Place Gambetta.
  static const start = LatLon(44.8412, -0.5800);

  /// Simulated driving speed (m/s, about 50 km/h).
  static const speedMs = 14.0;

  /// Map style without tiles: a plain ground with a light grid, so moving and
  /// turning the map stays visible.
  /// Map style without tiles: a plain ground. The Bordeaux streets
  /// (web/preview/roads.json) are added on top once loaded.
  static String style(bool night) => jsonEncode({
        'version': 8,
        'sources': <String, dynamic>{},
        'layers': [
          {
            'id': 'bg',
            'type': 'background',
            'paint': {'background-color': night ? '#2b3440' : '#ece9e1'},
          },
        ],
      });

  static const _places = [
    Place('Carrefour Bordeaux Lac', 'Avenue des 40 Journaux, 33300 Bordeaux', LatLon(44.8826, -0.5654)),
    Place('Carrefour Market Chartrons', 'Cours Balguerie-Stuttenberg, 33300 Bordeaux', LatLon(44.8573, -0.5712)),
    Place('Carrefour Mérignac Soleil', 'Avenue de la Somme, 33700 Mérignac', LatLon(44.8331, -0.6553)),
    Place('Carrefour Lormont', 'Rue du Professeur Pierre Pellegrin, 33310 Lormont', LatLon(44.8794, -0.5214)),
    Place('La Rochelle', '17000 La Rochelle', LatLon(46.1603, -1.1511)),
    Place('Niort', '79000 Niort', LatLon(46.3237, -0.4588)),
    Place('Saintes', '17100 Saintes', LatLon(45.7464, -0.6334)),
    Place('Mérignac Centre', '33700 Mérignac', LatLon(44.8386, -0.6436)),
    Place('Bassins à flot', '33300 Bordeaux', LatLon(44.8659, -0.5552)),
    Place('Gare Saint-Jean', '33800 Bordeaux', LatLon(44.8256, -0.5562)),
    Place('Rue Fondaudège', '33000 Bordeaux', LatLon(44.8490, -0.5830)),
    Place('Montussan', '33450 Montussan', LatLon(44.8811, -0.4214)),
  ];

  static List<Place> search(String query, LatLon? near) {
    final q = DemoRoads.normalize(query.trim());
    final from = near ?? start;
    final hits = _places
        .where((p) => DemoRoads.normalize('${p.name} ${p.subtitle}').contains(q))
        .toList();
    // Any Bordeaux street of the preview map, by name ("3 rue de la paix").
    for (final (name, pos) in DemoRoads.loaded?.findStreets(query) ?? const <(String, LatLon)>[]) {
      if (hits.any((h) => h.name == name)) continue;
      hits.add(Place(name, 'Bordeaux', pos));
    }
    hits.sort((a, b) => distanceMeters(from, a.position).compareTo(distanceMeters(from, b.position)));
    return [
      for (final p in hits.take(10))
        Place(p.name, '${p.subtitle} · ${formatDistance(distanceMeters(from, p.position))}', p.position),
    ];
  }

  /// Three plausible routes: a direct one and two that bend to each side.
  static RoutePlan plan(LatLon from, LatLon to, RouteMode mode,
      {bool alternatives = true, RouteAvoid avoid = const RouteAvoid()}) {
    final streets = DemoRoads.loaded;
    if (streets != null && streets.contains(from) && streets.contains(to)) {
      final routes = streets.routes(from, to, mode, avoid);
      if (routes.isNotEmpty) {
        // Each mode has its own 3 routes; Rapide lists them quickest first,
        // the others keep their mode's preference order.
        if (mode == RouteMode.fast) {
          routes.sort((a, b) => a.travelTimeSeconds.compareTo(b.travelTimeSeconds));
        }
        final chosen = routes.first;
        final fastest = routes.reduce((a, b) => b.travelTimeSeconds < a.travelTimeSeconds ? b : a);
        return RoutePlan(chosen, fastest, alternatives ? routes.skip(1).toList() : const []);
      }
    }
    final direct = distanceMeters(from, to);
    // Mode decides how fast and how "motorway" each variant is.
    final variants = <(double bend, double kmh, double motorway, String label)>[
      (0.0, mode == RouteMode.chill && avoid.motorways ? 55 : 70, 0.5, 'A'), // Chill: the motorway mix
      (0.18, mode == RouteMode.fast ? 62 : 58, 0.2, 'B'),
      (-0.12, 50, 0.0, 'C'),
    ];
    final routes = [
      for (final v in variants)
        _route(from, to, bend: v.$1, kmh: v.$2, motorwayShare: direct > 15000 && !avoid.motorways ? v.$3 : 0, label: v.$4),
    ];
    routes.sort((a, b) => a.travelTimeSeconds.compareTo(b.travelTimeSeconds));
    final chosen = mode == RouteMode.chill && avoid.motorways
        ? routes.reduce((a, b) => a.motorwayShare <= b.motorwayShare ? a : b)
        : routes.first;
    return RoutePlan(chosen, routes.first,
        alternatives ? routes.where((r) => !identical(r, chosen)).toList() : const []);
  }

  static const _streets = [
    'Cours de l\'Intendance',
    'Rue Fondaudège',
    'Cours Édouard Vaillant',
    'Quai des Chartrons',
    'Avenue Thiers',
    'Rue Judaïque',
  ];

  static RouteResult _route(LatLon a, LatLon b,
      {required double bend, required double kmh, required double motorwayShare, required String label}) {
    // Quadratic curve through a control point pushed sideways by [bend].
    final midLat = (a.lat + b.lat) / 2, midLon = (a.lon + b.lon) / 2;
    final dLat = b.lat - a.lat, dLon = b.lon - a.lon;
    final ctrl = LatLon(midLat - dLon * bend, midLon + dLat * bend);
    final n = math.max(20, (distanceMeters(a, b) / 60).round().clamp(20, 600));
    final pts = <LatLon>[
      for (var i = 0; i <= n; i++)
        () {
          final t = i / n;
          final u = 1 - t;
          // A slight zigzag makes it look like streets, not a ruler line.
          final wiggle = (i % 8 < 4 ? 1 : -1) * 0.00012 * math.sin(t * math.pi);
          return LatLon(
            u * u * a.lat + 2 * u * t * ctrl.lat + t * t * b.lat + wiggle,
            u * u * a.lon + 2 * u * t * ctrl.lon + t * t * b.lon,
          );
        }(),
    ];
    final cum = cumulativeDistances(pts);
    final length = cum.last;
    final seconds = (length / (kmh / 3.6)).round();
    final kinds = ['TURN_RIGHT', 'TURN_LEFT', 'ROUNDABOUT_RIGHT', 'KEEP_LEFT', 'TURN_RIGHT'];
    final maneuvers = <Maneuver>[
      for (var k = 1; k <= 5; k++)
        Maneuver(
          length * k / 6,
          kinds[k - 1],
          L10n.en
              ? 'Turn ${kinds[k - 1].contains('LEFT') ? 'left' : 'right'} onto ${_streets[k % _streets.length]}.'
              : 'Tournez à ${kinds[k - 1].contains('LEFT') ? 'gauche' : 'droite'} dans ${_streets[k % _streets.length]}.',
        ),
      Maneuver(length, 'ARRIVE', tr('Vous êtes arrivé.', 'You have arrived.')),
    ];
    final mwStart = length * 0.3, mwEnd = mwStart + length * motorwayShare;
    return RouteResult(
      label: label,
      points: pts,
      travelTimeSeconds: seconds + (label == 'A' ? 180 : 0),
      trafficDelaySeconds: label == 'A' ? 180 : 0,
      lengthMeters: length,
      motorwayMeters: length * motorwayShare,
      hasToll: false,
      maneuvers: maneuvers,
      traffic: label == 'A' ? [TrafficSection(length * 0.45, 180, 'JAM', length * 0.55)] : const [],
      speedLimits: [
        SpeedLimitSection(0, length * 0.3, 50),
        if (motorwayShare > 0) SpeedLimitSection(mwStart, mwEnd, 110),
        SpeedLimitSection(motorwayShare > 0 ? mwEnd : length * 0.3, length, 80),
      ],
      motorwayRanges: motorwayShare > 0 ? [(mwStart, mwEnd)] : const [],
    );
  }

  /// Invented cameras, to see danger areas without a trip. The first one is
  /// on the simulated jam, to see both on top of each other.
  static const cameras = [
    Camera(LatLon(44.8495, -0.5972), DangerZoneService.baseTolerance, 300),
    Camera(LatLon(44.8300, -0.5719), DangerZoneService.baseTolerance, 300),
    Camera(LatLon(44.8800, -0.5400), DangerZoneService.baseTolerance, 2000),
  ];

  /// One danger zone, to see the banner: over the start of the jam when the
  /// route has one (to see both together), else a third of the way.
  static List<DangerZone> zones(RouteResult r) {
    final start = r.traffic.isEmpty ? r.lengthMeters * 0.33 : math.max(0.0, r.traffic.first.startMeters - 200);
    return [DangerZone(start, math.min(r.lengthMeters, start + 400))];
  }
}

/// Drives along a route at [Demo.speedMs].
class DemoDriver {
  final RouteResult route;
  double along = 0;
  DemoDriver(this.route);

  /// Position and heading (degrees) after [seconds] more seconds.
  (LatLon, double) step(double seconds) {
    along = math.min(route.lengthMeters, along + Demo.speedMs * seconds);
    final cum = route.cumulated, pts = route.points;
    var i = 1;
    while (i < cum.length - 1 && cum[i] < along) {
      i++;
    }
    final a = pts[i - 1], b = pts[i];
    final seg = cum[i] - cum[i - 1];
    final t = seg <= 0 ? 0.0 : ((along - cum[i - 1]) / seg).clamp(0.0, 1.0);
    final p = LatLon(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t);
    final y = (b.lon - a.lon) * math.cos(a.lat * math.pi / 180);
    final heading = (math.atan2(y, b.lat - a.lat) * 180 / math.pi + 360) % 360;
    return (p, heading);
  }
}
