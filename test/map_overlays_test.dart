import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/danger_lines.dart';
import 'package:gps_lzrs/services/traffic_jams.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('danger lines: differences are added up, lon first', () {
    final lines = DangerLines.parse({
      'lines': [
        [-57000, 4484000, 100, -50, -20, 10],
      ],
    });
    expect([for (final p in lines.single) (p.lon, p.lat)], [(-0.57, 44.84), (-0.569, 44.8395), (-0.5692, 44.8396)]);
  });

  test('bundled danger lines have the legal lengths, never a short one', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final lines = await DangerLines.load();
    expect(lines.length, greaterThan(3000));
    for (final l in lines) {
      final meters = cumulativeDistances(l).last;
      expect(meters, inInclusiveRange(200, 4100), reason: '${l.first.lat}, ${l.first.lon}');
      expect(l.first.lat, inInclusiveRange(41, 51.5));
    }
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
