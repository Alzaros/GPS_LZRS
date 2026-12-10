import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/routing.dart';

RouteResult route(int s, double m) => RouteResult(
    label: 'x',
    points: const [LatLon(46, 0), LatLon(46, 0.1)],
    travelTimeSeconds: s,
    trafficDelaySeconds: 0,
    lengthMeters: m,
    motorwayMeters: 0,
    hasToll: false,
    maneuvers: const [],
    traffic: const []);

void main() {
  test('route plan offers at most 3 distinct choices and can switch', () {
    final a = route(1000, 10000), b = route(1100, 9000), c = route(1005, 10010), d = route(1300, 12000), e = route(1500, 15000);
    final plan = RoutePlan(a, a, [b, c, d, e]);
    expect(plan.options, [a, b, d]); // c is a copy of a
    final switched = plan.choose(b);
    expect(switched.chosen, b);
    expect(switched.options.first, b);
    expect(switched.options.contains(a), isTrue);
  });

  test('TomTom search: shop name, address and distance', () {
    final places = parseTomTomSearch({
      'results': [
        {
          'type': 'POI',
          'dist': 850.0,
          'poi': {'name': 'Carrefour Market'},
          'address': {'freeformAddress': '12 Rue X, 33000 Bordeaux'},
          'position': {'lat': 44.84, 'lon': -0.58},
        },
        {
          'type': 'Street',
          'address': {'freeformAddress': 'Rue Fondaudège, 33000 Bordeaux'},
          'position': {'lat': 44.85, 'lon': -0.58},
        },
      ],
    });
    expect(places.length, 2);
    expect(places[0].name, 'Carrefour Market');
    expect(places[0].subtitle, '12 Rue X, 33000 Bordeaux · 850 m');
    expect(places[1].name, 'Rue Fondaudège, 33000 Bordeaux');
    expect(places[1].position.lat, 44.85);
  });
}
