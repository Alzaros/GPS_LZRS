import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/sun.dart';

void main() {
  const bordeaux = LatLon(44.84, -0.58);

  void near(DateTime? actual, DateTime expected) {
    expect(actual, isNotNull);
    expect(actual!.difference(expected).inMinutes.abs(), lessThanOrEqualTo(3),
        reason: '$actual vs $expected');
  }

  // Reference times from the astral Python library (UTC).
  test('Bordeaux sunrise and sunset match a reference library', () {
    // 10 Dec 2026: 08:29 and 17:21 Paris time.
    final winter = SunTimes.compute(DateTime.utc(2026, 12, 10, 12), bordeaux);
    near(winter.sunrise, DateTime.utc(2026, 12, 10, 7, 29));
    near(winter.sunset, DateTime.utc(2026, 12, 10, 16, 21));
    // 21 Jun 2026: 06:16 and 21:52 Paris time.
    final summer = SunTimes.compute(DateTime.utc(2026, 6, 21, 12), bordeaux);
    near(summer.sunrise, DateTime.utc(2026, 6, 21, 4, 16));
    near(summer.sunset, DateTime.utc(2026, 6, 21, 19, 52));
  });

  test('night follows the sun, not fixed hours', () {
    expect(SunTimes.isNight(DateTime.utc(2026, 12, 10, 16, 45), bordeaux), isTrue); // 17:45 local
    expect(SunTimes.isNight(DateTime.utc(2026, 12, 10, 12), bordeaux), isFalse);
    expect(SunTimes.isNight(DateTime.utc(2026, 6, 21, 18, 30), bordeaux), isFalse); // 20:30 local
    expect(SunTimes.isNight(DateTime.utc(2026, 6, 21, 21, 0), bordeaux), isTrue);
  });

  test('polar night and midnight sun', () {
    const tromso = LatLon(69.65, 18.96);
    expect(SunTimes.isNight(DateTime.utc(2026, 12, 21, 12), tromso), isTrue);
    expect(SunTimes.isNight(DateTime.utc(2026, 6, 21, 0), tromso), isFalse);
  });
}
