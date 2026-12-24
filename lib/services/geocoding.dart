import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../demo.dart';
import '../geo.dart';
import '../i18n.dart';
import 'safe_error.dart';

class Place {
  final String name;
  final String subtitle;
  final LatLon position;
  const Place(this.name, this.subtitle, this.position);

  Map<String, dynamic> toJson() => {'name': name, 'subtitle': subtitle, ...position.toJson()};
  factory Place.fromJson(Map<String, dynamic> j) =>
      Place(j['name'] as String, j['subtitle'] as String? ?? '', LatLon.fromJson(j));
}

/// Thrown when every search provider failed (network, refused key...), so
/// the screen can say why instead of "no results".
class SearchException implements Exception {
  final List<String> failures;
  SearchException(this.failures);
  @override
  String toString() => failures.join(' · ');
}

/// Address and place search.
///
/// Two providers are asked at the same time and their answers merged:
/// - IGN Géoplateforme (official French address base BAN + IGN points of
///   interest, free, no key): the reference for "3 rue de la Paix";
/// - TomTom Search: shops, fuel stations, restaurants ("Carrefour"),
///   nearest first around the car.
/// Photon (OpenStreetMap) is only asked when both found nothing.
class GeocodingService {
  final http.Client _client;
  GeocodingService([http.Client? client]) : _client = client ?? http.Client();

  static const _headers = {'User-Agent': 'GPS-LZRS/1.0 (personal navigation app)'};
  static const _timeout = Duration(seconds: 8);

  /// About 1 km: enough to rank nearby results first without telling the
  /// search services exactly where the car is.
  static String _coarse(double degrees) => degrees.toStringAsFixed(2);

  Future<List<Place>> search(String query, {LatLon? near}) async {
    final q = query.trim();
    if (q.length < 3) return const [];
    if (Demo.enabled) return Demo.search(q, near);
    final failures = <String>[];
    Future<List<Place>> guard(String name, Future<List<Place>> Function() f) async {
      try {
        return await f();
      } catch (e) {
        failures.add('$name: ${safeError(e)}');
        return const <Place>[];
      }
    }

    final answers = await Future.wait([
      guard('IGN', () => searchIgn(q, near: near)),
      if (Config.tomtomKey.isNotEmpty) guard('TomTom', () => searchTomTom(q, near: near)),
    ]);
    final ign = answers[0];
    final tomtom = answers.length > 1 ? answers[1] : const <Place>[];
    final merged = mergePlaces(
      looksLikeAddress(q) ? [ign, tomtom] : [tomtom, ign],
      limit: 10,
    );
    if (merged.isNotEmpty) return merged;
    final photon = await guard('Photon', () => searchPhoton(q, near: near));
    if (photon.isNotEmpty) return photon;
    if (failures.length >= answers.length + 1) throw SearchException(failures);
    return const [];
  }

  Future<List<Place>> searchTomTom(String query, {LatLon? near}) async {
    // The query is one path segment: Uri encodes it once (encoding it
    // ourselves first sent "3%2520rue..." and TomTom found nothing).
    final uri = Uri(
      scheme: 'https',
      host: 'api.tomtom.com',
      pathSegments: ['search', '2', 'search', '$query.json'],
      queryParameters: {
        'key': Config.tomtomKey,
        'language': L10n.tomtomLanguage,
        'limit': '8',
        'typeahead': 'true',
        'countrySet': 'FR',
        if (near != null) 'lat': near.lat.toString(),
        if (near != null) 'lon': near.lon.toString(),
      },
    );
    final res = await _client.get(uri).timeout(_timeout);
    if (res.statusCode != 200) throw http.ClientException('HTTP ${res.statusCode}');
    return parseTomTomSearch(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
  }

  /// IGN Géoplateforme geocoder (replaces api-adresse.data.gouv.fr).
  Future<List<Place>> searchIgn(String query, {LatLon? near}) async {
    final uri = Uri.https('data.geopf.fr', '/geocodage/search', {
      'q': query,
      'index': 'address,poi',
      'limit': '8',
      if (near != null) 'lat': _coarse(near.lat),
      if (near != null) 'lon': _coarse(near.lon),
    });
    final res = await _client.get(uri, headers: _headers).timeout(_timeout);
    if (res.statusCode != 200) throw http.ClientException('HTTP ${res.statusCode}');
    return parseIgnSearch(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>, near: near);
  }

  /// Town around [p], or null when it cannot be told. IGN gets [p] within
  /// about 1 km, like for a search: enough for a town.
  Future<String?> townAt(LatLon p) async {
    if (Demo.enabled) return null;
    try {
      final uri = Uri.https('data.geopf.fr', '/geocodage/reverse', {
        'index': 'parcel', // addresses find nothing far from houses
        'limit': '1',
        'lat': _coarse(p.lat),
        'lon': _coarse(p.lon),
      });
      final res = await _client.get(uri, headers: _headers).timeout(_timeout);
      if (res.statusCode != 200) return null;
      return parseIgnTown(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
    } catch (_) {
      return null; // no connection
    }
  }

  Future<List<Place>> searchPhoton(String query, {LatLon? near}) async {
    final uri = Uri.https('photon.komoot.io', '/api/', {
      'q': query,
      if (L10n.lang == 'fr' || L10n.lang == 'en') 'lang': L10n.lang,
      'limit': '6',
      if (near != null) 'lat': _coarse(near.lat),
      if (near != null) 'lon': _coarse(near.lon),
    });
    final res = await _client.get(uri, headers: _headers).timeout(_timeout);
    if (res.statusCode != 200) throw http.ClientException('HTTP ${res.statusCode}');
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

/// True when [q] reads like a street address ("3 rue de la paix", "allée
/// des pins"): official addresses are then listed before shops.
bool looksLikeAddress(String q) {
  final s = q.trim().toLowerCase();
  if (RegExp(r'^\d+\s*(bis|ter)?\b').hasMatch(s)) return true;
  return RegExp(r'\b(rue|avenue|av|bd|boulevard|chemin|place|allée|allee|impasse|route|cours|quai|square|lotissement|résidence|residence|lieu-dit)\b')
      .hasMatch(s);
}

/// Concatenates [lists] in order, dropping a place that repeats one already
/// kept (same spot within 40 m and the same first word).
List<Place> mergePlaces(List<List<Place>> lists, {int limit = 10}) {
  String key(String s) => s.toLowerCase().split(RegExp(r'[\s,]+')).firstWhere((w) => w.isNotEmpty, orElse: () => '');
  final out = <Place>[];
  for (final list in lists) {
    for (final p in list) {
      final dup = out.any((o) =>
          distanceMeters(o.position, p.position) < 40 && key(o.name) == key(p.name));
      if (!dup) out.add(p);
      if (out.length >= limit) return out;
    }
  }
  return out;
}

/// Town of the first result of an IGN answer.
String? parseIgnTown(Map<String, dynamic> json) {
  for (final f in json['features'] as List? ?? const []) {
    final city = ((f as Map)['properties'] as Map?)?['city'];
    final name = city is List ? city.firstOrNull : city;
    if (name is String && name.isNotEmpty) return name;
  }
  return null;
}

/// IGN Géoplateforme answer (GeoJSON) to places. Address results carry
/// `label`/`name`/`postcode`/`city`; points of interest have lists for
/// `name`, `postcode` and `city`, and a `toponym`.
List<Place> parseIgnSearch(Map<String, dynamic> json, {LatLon? near}) {
  String? first(Object? v) {
    if (v is String) return v.isEmpty ? null : v;
    if (v is List) {
      for (final e in v) {
        if (e is String && e.isNotEmpty) return e;
      }
    }
    return null;
  }

  final out = <Place>[];
  for (final f in json['features'] as List? ?? const []) {
    final feature = f as Map<String, dynamic>;
    final geometry = feature['geometry'] as Map<String, dynamic>?;
    final c = geometry?['coordinates'] as List?;
    if (c == null || c.length < 2) continue;
    final pos = LatLon((c[1] as num).toDouble(), (c[0] as num).toDouble());
    final p = feature['properties'] as Map<String, dynamic>? ?? const {};
    final type = p['_type'] as String? ?? (p.containsKey('toponym') ? 'poi' : 'address');
    final city = [first(p['postcode']), first(p['city'])].whereType<String>().join(' ');
    final String name;
    final List<String> details;
    if (type == 'poi') {
      name = first(p['toponym']) ?? first(p['name']) ?? tr('Lieu', 'Place');
      final category = first(p['category']);
      details = [?category, if (city.isNotEmpty) city];
    } else {
      final kind = p['type'] as String?;
      // Street or house number: "3 Rue de la Paix" + "33000 Bordeaux".
      // Town: "Saintes" + department/region context.
      name = first(p['name']) ?? first(p['label']) ?? tr('Adresse', 'Address');
      details = [
        if (kind == 'municipality') ?first(p['context']) else if (city.isNotEmpty) city,
      ];
    }
    final subtitle = [
      ...details,
      if (near != null) formatDistance(distanceMeters(near, pos)),
    ].join(' · ');
    out.add(Place(name, subtitle, pos));
  }
  return out;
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
