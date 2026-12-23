import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/map_overlays.dart';
import 'package:gps_lzrs/services/danger_zones.dart';
import 'package:gps_lzrs/services/traffic_jams.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('zone length comes from the speed limit of the official list', () {
    final cams = DangerZoneService.parseCameras(
        'Numéro de radar;Type de radar;Date de mise en service;VMA ;Latitude; Longitude\r\n'
        '1;ETF;x;130;+45.36100;+4.25260\r\n'
        '2;ETT;x;80;+45.36100;+4.25260\r\n'
        '3;ETF;x;50;+45.36100;+4.25260\r\n'
        '4;ETFR;x;NA;+45.36100;+4.25260\r\n'
        '5;ETPN;x;NA;+45.36100;+4.25260\r\n');
    expect([for (final c in cams) c.zoneMeters], [4000, 2000, 300, 300, 2000]);
  });

  test('a danger area contains its camera, is stable and not centred on it', () {
    final cams = [
      for (var i = 0; i < 200; i++) Camera(LatLon(44 + i * 0.01, -0.5 + i * 0.007), 50, i.isEven ? 300 : 4000),
    ];
    final areas = DangerZoneService.areasFrom(cams);
    var total = 0.0;
    for (var i = 0; i < cams.length; i++) {
      final away = distanceMeters(cams[i].position, areas[i].center);
      expect(away, lessThan(areas[i].radiusMeters));
      total += away / areas[i].radiusMeters;
    }
    expect(total / cams.length, greaterThan(0.5));
    expect(DangerZoneService.areasFrom(cams).first.center.lat, areas.first.center.lat);
  });

  test('area radius on screen matches the ground size', () {
    final f = (MapOverlays.dangerGeoJson(const [DangerArea(LatLon(45, 0), 1000)])['features'] as List).single as Map;
    final r = (f['properties'] as Map)['r'] as double;
    // At zoom 12 and 45° north a pixel is about 13.5 m.
    expect(r * math.pow(2, 12), closeTo(74, 1));
  });

  test('refused traffic tiles are reported with their code', () async {
    final asked = <Uri>[];
    TrafficJamsService service(int flow, int incidents) => TrafficJamsService(MockClient((q) async {
          asked.add(q.url);
          return http.Response('', q.url.path.contains('/flow/') ? flow : incidents);
        }));
    const paris = LatLon(48.8566, 2.3522);
    expect(await service(200, 200).tileRefusal(paris), isNull);
    expect(asked.first.path, endsWith('/12/2074/1409.png'));
    expect(asked.last.path, endsWith('/incidents/12/2074/1409.pbf'));
    expect(await service(403, 200).tileRefusal(paris), 403);
    expect(await service(200, 429).tileRefusal(paris), 429);
  });
}
