import 'geo.dart';
import 'sun.dart';

/// Global app settings.
///
/// The TomTom key is never written in the code: it is injected at build
/// time with `--dart-define=TOMTOM_KEY=...` (GitHub secret).
class Config {
  static const tomtomKey = String.fromEnvironment('TOMTOM_KEY');

  /// OpenFreeMap base styles (OpenStreetMap data, free, no key).
  static const styleDay = 'https://tiles.openfreemap.org/styles/liberty';
  /// Night: "fiord" (dark blue-grey, readable streets) rather than "dark",
  /// which was far too black on the iPhone.
  static const styleNight = 'https://tiles.openfreemap.org/styles/fiord';

  /// TomTom live traffic tiles for the whole map, Waze-like: only roads
  /// slower than usual are coloured (orange to dark red), free-flowing roads
  /// stay untouched. Classic Traffic API, style `relative-delay`, which works
  /// with the same key as classic Routing. [dark] is kept for the call sites.
  static String trafficTiles(bool dark) =>
      'https://api.tomtom.com/traffic/map/4/tile/flow/relative-delay/{z}/{x}/{y}.png'
      '?key=$tomtomKey&tileSize=256&thickness=8';

  /// TomTom live incidents (jams, closed roads) as vector tiles, drawn by
  /// lib/map_overlays.dart. Counted in the 200,000 free vector tiles a
  /// month, not in the small Incident Details quota.
  static const incidentTiles =
      'https://api.tomtom.com/traffic/map/4/tile/incidents/{z}/{x}/{y}.pbf?key=$tomtomKey';

  /// Automatic night mode: dark between sunset and sunrise at [at] (the GPS
  /// position, or western France until the first fix).
  static bool isNight(DateTime now, [LatLon? at]) =>
      SunTimes.isNight(now, at ?? defaultPosition);

  /// Map centre before the first GPS fix (Niort).
  static const defaultPosition = LatLon(46.32, -0.46);

  /// Default max accepted detour for small-roads mode (minutes), compared
  /// with the fastest route, motorway included.
  static const defaultDetourMinutes = 30;

  /// Distance (m) from the route beyond which we are considered off-route.
  static const offRouteMeters = 80.0;

  /// Max wait for one HTTP request (dead zones must not block rerouting).
  static const httpTimeout = Duration(seconds: 12);

  /// Periodic recalculation while navigating, to follow traffic.
  static const rerouteEvery = Duration(minutes: 3);

  /// Between two searches for another route while driving, when the current
  /// one has no new jam (each search costs several TomTom requests).
  static const searchEvery = Duration(minutes: 5);
}
