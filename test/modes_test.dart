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
  test('Chill puts routes Normal shows behind new ones', () {
    final a = route(1000, 10000), b = route(1200, 12000);
    final ch = route(1400, 13000);
    final plans = separateModes({
      RouteMode.chill: RoutePlan(ch, ch, [route(1202, 12020) /* copy of b */, route(1500, 14000)]),
      RouteMode.normal: RoutePlan(a, a, [b]),
    });
    expect(plans[RouteMode.normal]!.options, [a, b]);
    final chill = plans[RouteMode.chill]!.options;
    expect(chill.first, ch);
    expect(chill[1].travelTimeSeconds, 1500);
  });

  test('two modes, Normal first; the names saved by earlier versions still work', () {
    expect(RouteMode.values, [RouteMode.normal, RouteMode.chill]);
    expect(RouteMode.fromName('fast'), RouteMode.normal);
    expect(RouteMode.fromName('normal'), RouteMode.normal);
    expect(RouteMode.fromName('chill'), RouteMode.chill);
    expect(RouteMode.fromName(null), RouteMode.normal);
  });

  test('Chill alternatives: least big road within the slider first', () {
    final calm = route(2000, 20000, major: 0);
    final some = route(1900, 19000, major: 6000); // 6 km of N for 100 s
    final slow = route(5000, 30000, major: 0);
    expect(chillOrder([slow, some, calm], 2400), [calm, some, slow]);
  });
}
