import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/routing.dart';

RouteResult route(int s, double m, {double major = 0}) => RouteResult(
    label: 'x',
    points: const [LatLon(46, 0), LatLon(46, 0.1)],
    travelTimeSeconds: s,
    trafficDelaySeconds: 0,
    lengthMeters: m,
    motorwayMeters: 0,
    hasToll: false,
    maneuvers: const [],
    traffic: const [])
  ..majorRoadMeters = major;

void main() {
  test('Normal and Chill put routes another mode shows behind new ones', () {
    final a = route(1000, 10000), b = route(1100, 11000), c = route(1200, 12000);
    final n1 = route(1050, 9500), d = route(1300, 9000);
    final ch = route(1400, 13000);
    final plans = separateModes({
      RouteMode.fast: RoutePlan(a, a, [b, c]),
      RouteMode.normal: RoutePlan(n1, n1, [route(1001, 10010) /* copy of a */, d]),
      RouteMode.chill: RoutePlan(ch, ch, [route(1202, 12020) /* copy of c */, route(1500, 14000)]),
    });
    expect(plans[RouteMode.fast]!.options, [a, b, c]);
    final normal = plans[RouteMode.normal]!.options;
    expect(normal.first, n1);
    expect(normal[1], d); // new route first
    expect(normal.length, 3);
    final chill = plans[RouteMode.chill]!.options;
    expect(chill.first, ch);
    expect(chill[1].travelTimeSeconds, 1500);
  });

  test('Chill alternatives: least big road within the slider first', () {
    final calm = route(2000, 20000, major: 0);
    final some = route(1900, 19000, major: 3000);
    final slow = route(5000, 30000, major: 0);
    expect(chillOrder([slow, some, calm], 2400), [calm, some, slow]);
  });
}
