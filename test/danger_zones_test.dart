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

  test('imprecise cameras (3 decimals) still give a zone', () {
    expect(DangerZoneService.toleranceFor(6), closeTo(50, 1));
    expect(DangerZoneService.toleranceFor(3), greaterThan(100));
    expect(DangerZoneService.toleranceFor(1), DangerZoneService.maxTolerance);
    const csv = 'Numéro;Type;Date;VMA ;Latitude; Longitude\n1;ETT;x;80;+46.001;+0.05\n2;ETT;x;80;+46.000700;+0.060000\n';
    final cams = DangerZoneService.parseCameras(csv);
    expect(cams, hasLength(2));
    // 46.001 is ~110 m north of the route: dropped before, kept now.
    final route = straightRoute();
    expect(DangerZoneService.zonesFrom([cams[0].position], route), isEmpty);
    expect(DangerZoneService.zonesFromCameras([cams[0]], route), hasLength(1));
    // A precise camera 78 m away is on another road.
    expect(DangerZoneService.zonesFromCameras([cams[1]], route), isEmpty);
  });

  test('announced 500 m before, kept until the end of the zone', () {
    const zones = [DangerZone(1000, 1300), DangerZone(3000, 5000)];
    expect(nextDangerZone(zones, 400), isNull);
    expect(nextDangerZone(zones, 520), zones[0]);
    expect(nextDangerZone(zones, 1299), zones[0]);
    expect(nextDangerZone(zones, 1400), isNull);
    expect(nextDangerZone(zones, 2600), zones[1]);
    expect(nextDangerZone(zones, 4900), zones[1]);
    expect(nextDangerZone(zones, 5100), isNull);
  });

  test('zone stretch to draw in purple', () {
    final route = straightRoute();
    final part = sliceLine(route.points, route.cumulated, 1000, 1500);
    expect(part.length, greaterThanOrEqualTo(2));
    final along0 = projectOnPolyline(part.first, route.points).alongMeters;
    final along1 = projectOnPolyline(part.last, route.points).alongMeters;
    expect(along0, closeTo(1000, 1));
    expect(along1, closeTo(1500, 1));
  });
}
