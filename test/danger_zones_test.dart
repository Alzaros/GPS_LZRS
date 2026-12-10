import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/danger_zones.dart';
import 'package:gps_lzrs/services/routing.dart';

RouteResult straightRoute({List<(double, double)> motorway = const []}) => RouteResult(
      label: 'test',
      points: [for (var i = 0; i <= 100; i++) LatLon(46.0, i * 0.001)], // ~7.7 km
      travelTimeSeconds: 600,
      trafficDelaySeconds: 0,
      lengthMeters: 7700,
      motorwayMeters: 0,
      hasToll: false,
      maneuvers: const [],
      traffic: const [],
      motorwayRanges: motorway,
    );

void main() {
  test('CSV parsing finds coordinates with semicolons and decimal commas', () {
    const csv = 'id;Latitude;Longitude;type\n1;"46,0001";"0,05";fixe\n2;bad;row;x\n';
    final pts = DangerZoneService.parseCsv(csv);
    expect(pts, hasLength(1));
    expect(pts.first.lat, closeTo(46.0001, 1e-9));
  });

  test('a camera on the route gives a 2 km zone that contains it', () {
    final route = straightRoute();
    final zones = DangerZoneService.zonesFrom(const [LatLon(46.0001, 0.05)], route);
    expect(zones, hasLength(1));
    final camAlong = projectOnPolyline(const LatLon(46.0001, 0.05), route.points).alongMeters;
    expect(zones.first.startMeters, lessThanOrEqualTo(camAlong));
    expect(zones.first.endMeters, greaterThanOrEqualTo(camAlong));
    expect(zones.first.lengthMeters, closeTo(2000, 1));
  });

  test('cameras far from the route are ignored; motorway zones are 4 km', () {
    final route = straightRoute(motorway: const [(0, 7700)]);
    final zones = DangerZoneService.zonesFrom(const [LatLon(46.01, 0.05), LatLon(46.0, 0.06)], route);
    expect(zones, hasLength(1));
    expect(zones.first.lengthMeters, lessThanOrEqualTo(4000));
  });
}
