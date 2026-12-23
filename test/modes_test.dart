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
  test('Rapide and Chill put routes another mode shows behind new ones', () {
    final n1 = route(1050, 9500), n2 = route(1100, 11000), n3 = route(1300, 9000);
    final a = route(1000, 10000), b = route(1200, 12000);
    final ch = route(1400, 13000);
    final plans = separateModes({
      RouteMode.fast: RoutePlan(a, a, [route(1101, 11010) /* copy of n2 */, b]),
      RouteMode.normal: RoutePlan(n1, n1, [n2, n3]),
      RouteMode.chill: RoutePlan(ch, ch, [route(1202, 12020) /* copy of b */, route(1500, 14000)]),
    });
    expect(plans[RouteMode.normal]!.options, [n1, n2, n3]);
    final fast = plans[RouteMode.fast]!.options;
    expect(fast.first, a);
    expect(fast[1], b); // a new route before the one Normal shows
    expect(fast.length, 3);
    final chill = plans[RouteMode.chill]!.options;
    expect(chill.first, ch);
    expect(chill[1].travelTimeSeconds, 1500);
  });

  test('Rapide is never slower than Normal, except to avoid a jam', () {
    RouteResult r(int seconds, double m, int delay) => RouteResult(
        label: 'x', points: const [LatLon(46, 0), LatLon(46, 0.1)], travelTimeSeconds: seconds,
        trafficDelaySeconds: delay, lengthMeters: m, motorwayMeters: 0, hasToll: false,
        maneuvers: const [], traffic: const []);
    final slow = r(6240, 193000, 0), quick = r(6120, 187000, 0), jammed = r(6120, 187000, 600);
    final fast = RoutePlan(slow, slow);
    expect(neverSlowerThan(fast, RoutePlan(quick, quick)).options, [quick, slow]);
    // 2 min quicker but 10 min of it in a jam: Rapide keeps its road.
    expect(neverSlowerThan(fast, RoutePlan(jammed, jammed)).chosen, slow);
    // Motorways ticked off in one mode only: not comparable.
    expect(neverSlowerThan(fast, RoutePlan(quick, quick), sameRules: false).chosen, slow);
    // Legal-speed time against a live one: not comparable.
    expect(neverSlowerThan(fast, RoutePlan(r(6000, 180000, 0)..liveTraffic = false, quick)).chosen, slow);
  });

  test('Chill alternatives: least big road within the slider first', () {
    final calm = route(2000, 20000, major: 0);
    final some = route(1900, 19000, major: 6000); // 6 km of N for 100 s
    final slow = route(5000, 30000, major: 0);
    expect(chillOrder([slow, some, calm], 2400), [calm, some, slow]);
  });
}
