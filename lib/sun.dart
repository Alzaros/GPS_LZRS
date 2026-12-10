import 'dart:math' as math;

import 'geo.dart';

/// Sunrise and sunset computed on the phone (NOAA solar equations, accurate
/// to about a minute), so the automatic dark theme needs no network.
class SunTimes {
  /// Null when the sun does not rise or set that day (polar day or night).
  final DateTime? sunrise;
  final DateTime? sunset;

  /// True when the sun stays below the horizon all day.
  final bool polarNight;
  const SunTimes(this.sunrise, this.sunset, {this.polarNight = false});

  /// Sun times (UTC) at [at] for the UTC calendar day of [day].
  static SunTimes compute(DateTime day, LatLon at) {
    final d = day.toUtc();
    final dayOfYear = d.difference(DateTime.utc(d.year)).inDays + 1;
    final gamma = 2 * math.pi / 365 * (dayOfYear - 1);
    // Equation of time (minutes) and solar declination (radians).
    final eqTime = 229.18 *
        (0.000075 +
            0.001868 * math.cos(gamma) -
            0.032077 * math.sin(gamma) -
            0.014615 * math.cos(2 * gamma) -
            0.040849 * math.sin(2 * gamma));
    final decl = 0.006918 -
        0.399912 * math.cos(gamma) +
        0.070257 * math.sin(gamma) -
        0.006758 * math.cos(2 * gamma) +
        0.000907 * math.sin(2 * gamma) -
        0.002697 * math.cos(3 * gamma) +
        0.00148 * math.sin(3 * gamma);
    final lat = at.lat * math.pi / 180;
    // 90.833°: refraction and the sun's radius, as in official tables.
    const zenith = 90.833 * math.pi / 180;
    final cosHa = math.cos(zenith) / (math.cos(lat) * math.cos(decl)) - math.tan(lat) * math.tan(decl);
    if (cosHa > 1) return const SunTimes(null, null, polarNight: true);
    if (cosHa < -1) return const SunTimes(null, null);
    final haDeg = math.acos(cosHa) * 180 / math.pi;
    final midnight = DateTime.utc(d.year, d.month, d.day);
    DateTime at0(double minutes) => midnight.add(Duration(seconds: (minutes * 60).round()));
    return SunTimes(
      at0(720 - 4 * (at.lon + haDeg) - eqTime),
      at0(720 - 4 * (at.lon - haDeg) - eqTime),
    );
  }

  /// Whether it is dark at [now] at [at]: before sunrise or after sunset.
  static bool isNight(DateTime now, LatLon at) {
    final sun = compute(now, at);
    final rise = sun.sunrise, set = sun.sunset;
    if (rise == null || set == null) return sun.polarNight;
    final t = now.toUtc();
    return t.isBefore(rise) || !t.isBefore(set);
  }
}
