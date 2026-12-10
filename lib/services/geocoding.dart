import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../demo.dart';
import '../geo.dart';
import '../i18n.dart';

class Place {
  final String name;
  final String subtitle;
  final LatLon position;
  const Place(this.name, this.subtitle, this.position);

  Map<String, dynamic> toJson() => {'name': name, 'subtitle': subtitle, ...position.toJson()};
  factory Place.fromJson(Map<String, dynamic> j) =>
      Place(j['name'] as String, j['subtitle'] as String? ?? '', LatLon.fromJson(j));
}

/// Address and place search.
///
/// TomTom Search first: addresses and points of interest (shops, fuel...),
/// nearest first around the car, so "Carrefour" lists the nearby stores.
/// Photon (OpenStreetMap, no key) is the fallback when TomTom fails.
class GeocodingService {
  final http.Client _client;
  GeocodingService([http.Client? client]) : _client = client ?? http.Client();

  Future<List<Place>> search(String query, {LatLon? near}) async {
    final q = query.trim();
    if (q.length < 3) return const [];
    if (Demo.enabled) return Demo.search(q, near);
    if (Config.tomtomKey.isNotEmpty) {
      try {
        final r = await searchTomTom(q, near: near);
        if (r.isNotEmpty) return r;
      } catch (_) {
        // Photon below
      }
    }
    return searchPhoton(q, near: near);
  }

  Future<List<Place>> searchTomTom(String query, {LatLon? near}) async {
    final uri = Uri.https('api.tomtom.com', '/search/2/search/${Uri.encodeComponent(query)}.json', {
      'key': Config.tomtomKey,
      'language': L10n.tomtomLanguage,
      'limit': '8',
      'typeahead': 'true',
      'countrySet': 'FR',
      if (near != null) 'lat': near.lat.toString(),
      if (near != null) 'lon': near.lon.toString(),
    });
    final res = await _client.get(uri).timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) throw http.ClientException('TomTom search ${res.statusCode}');
    return parseTomTomSearch(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
  }

  Future<List<Place>> searchPhoton(String query, {LatLon? near}) async {
    final uri = Uri.https('photon.komoot.io', '/api/', {
      'q': query,
      'lang': L10n.lang,
      'limit': '6',
      if (near != null) 'lat': near.lat.toString(),
      if (near != null) 'lon': near.lon.toString(),
    });
    final res = await _client.get(uri).timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return const [];
    final json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return [
      for (final f in json['features'] as List? ?? const [])
        _toPlace(f as Map<String, dynamic>),
    ];
  }

  Place _toPlace(Map<String, dynamic> f) {
    final p = f['properties'] as Map<String, dynamic>;
    final c = (f['geometry'] as Map)['coordinates'] as List;
    final street = [p['housenumber'], p['street']].whereType<String>().join(' ');
    final name = (p['name'] as String?) ?? (street.isNotEmpty ? street : tr('Lieu', 'Place'));
    final subtitle = [
      if (p['name'] != null && street.isNotEmpty) street,
      [p['postcode'], p['city']].whereType<String>().join(' '),
    ].where((s) => s.isNotEmpty).join(', ');
    return Place(name, subtitle, LatLon((c[1] as num).toDouble(), (c[0] as num).toDouble()));
  }
}


/// TomTom Search results to places: shop or place name as title, address
/// and distance from the car as subtitle.
List<Place> parseTomTomSearch(Map<String, dynamic> json) {
  final out = <Place>[];
  for (final e in json['results'] as List? ?? const []) {
    final r = e as Map<String, dynamic>;
    final pos = r['position'] as Map<String, dynamic>?;
    if (pos == null) continue;
    final address = r['address'] as Map<String, dynamic>? ?? const {};
    final poiName = (r['poi'] as Map<String, dynamic>?)?['name'] as String?;
    final free = address['freeformAddress'] as String? ?? '';
    final dist = (r['dist'] as num?)?.toDouble();
    final name = poiName ?? (free.isNotEmpty ? free : tr('Lieu', 'Place'));
    final subtitle = [
      if (poiName != null && free.isNotEmpty) free,
      if (dist != null) formatDistance(dist),
    ].join(' · ');
    out.add(Place(name, subtitle, LatLon((pos['lat'] as num).toDouble(), (pos['lon'] as num).toDouble())));
  }
  return out;
}
