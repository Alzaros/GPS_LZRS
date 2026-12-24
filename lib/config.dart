import 'package:flutter/foundation.dart' show kReleaseMode;

import 'geo.dart';
import 'sun.dart';

/// Global app settings.
///
/// The TomTom key is neither in the code nor in the published app: each user
/// types their own in the settings, and it stays on the phone.
class Config {
  /// Loaded from [SettingsStore] at startup. `--dart-define=TOMTOM_KEY=...`
  /// is for tests and debug runs only. Release builds ignore it: a key
  /// compiled into an .ipa can be read by anyone who downloads it.
  static String tomtomKey = buildKey;
  static const buildKey = kReleaseMode ? '' : String.fromEnvironment('TOMTOM_KEY');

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
  static String get incidentTiles =>
      'https://api.tomtom.com/traffic/map/4/tile/incidents/{z}/{x}/{y}.pbf?key=$tomtomKey';

  /// Automatic night mode: dark between sunset and sunrise at [at] (the GPS
  /// position, or western France until the first fix).
  static bool isNight(DateTime now, [LatLon? at]) =>
      SunTimes.isNight(now, at ?? defaultPosition);

  /// Map centre before the first GPS fix (Niort).
  static const defaultPosition = LatLon(46.32, -0.46);

  /// Default max accepted detour for small-roads mode, in percent of the time
  /// of the fastest route, motorway included (Alban: a ratio, not minutes).
  /// 40 % is what Niort-Bordeaux needs to leave the straight main roads.
  static const defaultDetourPercent = 40;

  /// Distance (m) from the route beyond which we are considered off-route.
  static const offRouteMeters = 80.0;

  /// Positions rougher than this (m) do not tell that the route was left.
  static const roughFixMeters = 100.0;

  /// No GPS news for this long during a trip: the car is parked.
  static const breakAfter = Duration(minutes: 5);

  /// Max wait for one HTTP request (dead zones must not block rerouting).
  static const httpTimeout = Duration(seconds: 12);

  /// Periodic recalculation while navigating, to follow traffic.
  static const rerouteEvery = Duration(minutes: 3);

  /// Between two searches for another route while driving, when the current
  /// one has no new jam (each search costs several TomTom requests).
  static const searchEvery = Duration(minutes: 5);
}
