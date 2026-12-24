import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> ignAddress() => {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'geometry': {'type': 'Point', 'coordinates': [-0.5791, 44.8432]},
          'properties': {
            'label': '3 Rue de la Paix 33000 Bordeaux',
            'name': '3 Rue de la Paix',
            'housenumber': '3',
            'street': 'Rue de la Paix',
            'postcode': '33000',
            'city': 'Bordeaux',
            'type': 'housenumber',
            '_type': 'address',
          },
        },
        {
          'type': 'Feature',
          'geometry': {'type': 'Point', 'coordinates': [-0.6334, 45.7464]},
          'properties': {
            'toponym': 'Gare de Saintes',
            'name': ['Gare de Saintes', 'Gare SNCF'],
            'category': ['gare voyageurs'],
            'postcode': ['17100'],
            'city': ['Saintes'],
            '_type': 'poi',
          },
        },
      ],
    };

void main() {
  test('address detection', () {
    expect(looksLikeAddress('3 rue de la paix'), isTrue);
    expect(looksLikeAddress('allée des pins'), isTrue);
    expect(looksLikeAddress('Carrefour'), isFalse);
    expect(looksLikeAddress('boulangerie'), isFalse);
  });

  test('IGN answer: address and point of interest', () {
    final places = parseIgnSearch(ignAddress(), near: const LatLon(44.8412, -0.58));
    expect(places.length, 2);
    expect(places[0].name, '3 Rue de la Paix');
    expect(places[0].subtitle, startsWith('33000 Bordeaux · '));
    expect(places[0].position.lat, closeTo(44.8432, 1e-6));
    expect(places[1].name, 'Gare de Saintes');
    expect(places[1].subtitle, startsWith('gare voyageurs · 17100 Saintes'));
  });

  test('TomTom query is encoded once (the build-19 bug)', () async {
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      if (req.url.host == 'api.tomtom.com') {
        return http.Response(jsonEncode({'results': []}), 200);
      }
      return http.Response(jsonEncode(ignAddress()), 200);
    });
    final service = GeocodingService(client);
    await service.searchTomTom('3 rue de la paix');
    final url = seen.single.toString();
    expect(url, contains('/search/2/search/3%20rue%20de%20la%20paix.json'));
    expect(url, isNot(contains('%25')));
  });

  test('IGN request asks addresses and points of interest near the car', () async {
    Uri? seen;
    final client = MockClient((req) async {
      seen = req.url;
      expect(req.headers['User-Agent'], contains('GPS-LZRS'));
      return http.Response(jsonEncode(ignAddress()), 200);
    });
    final places = await GeocodingService(client).searchIgn('3 rue de la paix', near: const LatLon(44.84123, -0.58456));
    expect(seen!.host, 'data.geopf.fr');
    expect(seen!.path, '/geocodage/search');
    expect(seen!.queryParameters['q'], '3 rue de la paix');
    expect(seen!.queryParameters['index'], 'address,poi');
    expect(seen!.queryParameters['lat'], '44.84');
    expect(places.first.name, '3 Rue de la Paix');
  });

  test('merge drops the same place found twice', () {
    const a = Place('Carrefour Lormont', 'x', LatLon(44.8794, -0.5214));
    const b = Place('Carrefour', 'y', LatLon(44.8795, -0.5214));
    const c = Place('3 Rue de la Paix', 'z', LatLon(44.8432, -0.5791));
    expect(mergePlaces([[a], [b, c]]), [a, c]);
  });

  test('every provider down gives an explicit error, not "no results"', () async {
    final client = MockClient((req) async => http.Response('nope', 503));
    expect(
      () => GeocodingService(client).search('3 rue de la paix'),
      throwsA(isA<SearchException>()),
    );
  });
}
