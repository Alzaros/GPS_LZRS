import 'dart:convert';

import 'package:http/http.dart' as http;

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

/// Address search with Photon (OpenStreetMap data, free, no key).
class GeocodingService {
  final http.Client _client;
  GeocodingService([http.Client? client]) : _client = client ?? http.Client();

  Future<List<Place>> search(String query, {LatLon? near}) async {
    if (query.trim().length < 3) return const [];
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
