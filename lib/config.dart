/// Global app settings.
///
/// The TomTom key is never written in the code: it is injected at build
/// time with `--dart-define=TOMTOM_KEY=...` (GitHub secret).
class Config {
  static const tomtomKey = String.fromEnvironment('TOMTOM_KEY');

  /// OpenFreeMap base styles (OpenStreetMap data, free, no key).
  static const styleDay = 'https://tiles.openfreemap.org/styles/liberty';
  static const styleNight = 'https://tiles.openfreemap.org/styles/dark';

  /// TomTom real-time traffic flow tiles (Orbis, raster).
  static String trafficTiles(bool dark) =>
      'https://api.tomtom.com/maps/orbis/traffic/flow/raster/tile/{z}/{x}/{y}'
      '?apiVersion=2&key=$tomtomKey&style=${dark ? 'dark' : 'light'}&tileSize=256';

  /// Automatic night mode between 7 pm and 7 am.
  static bool isNight(DateTime now) => now.hour >= 19 || now.hour < 7;

  /// Default max accepted detour for small-roads mode (minutes).
  static const defaultDetourMinutes = 10;

  /// Distance (m) from the route beyond which we are considered off-route.
  static const offRouteMeters = 80.0;

  /// Max wait for one HTTP request (dead zones must not block rerouting).
  static const httpTimeout = Duration(seconds: 12);

  /// Periodic recalculation while navigating, to follow traffic.
  static const rerouteEvery = Duration(minutes: 3);
}
