import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../geo.dart';

/// A problem reported by the driver with one tap while driving.
///
/// It captures where and when it happened and what the app was doing, so the
/// issue can be looked at later (wrong turn, missing jam, bad speed limit...).
class ProblemReport {
  final DateTime time;
  final LatLon position;
  final double? speedKmh;
  final String mode;
  final String? destination;
  final LatLon? destinationPosition;
  final double? routeLengthMeters;
  final int? routeSeconds;
  final double? alongMeters;
  final String? nextInstruction;

  /// The current route, simplified to keep the log small.
  final List<LatLon> route;
  String note;

  ProblemReport({
    required this.time,
    required this.position,
    required this.mode,
    this.speedKmh,
    this.destination,
    this.destinationPosition,
    this.routeLengthMeters,
    this.routeSeconds,
    this.alongMeters,
    this.nextInstruction,
    this.route = const [],
    this.note = '',
  });

  Map<String, dynamic> toJson() => {
    'time': time.toIso8601String(),
    'lat': position.lat,
    'lon': position.lon,
    'speed_kmh': speedKmh,
    'mode': mode,
    'destination': destination,
    'destination_lat': destinationPosition?.lat,
    'destination_lon': destinationPosition?.lon,
    'route_length_m': routeLengthMeters,
    'route_seconds': routeSeconds,
    'along_m': alongMeters,
    'next_instruction': nextInstruction,
    'route': [
      for (final p in route) [p.lon, p.lat],
    ],
    'note': note,
  };

  factory ProblemReport.fromJson(Map<String, dynamic> j) {
    double? d(String k) => (j[k] as num?)?.toDouble();
    final dLat = d('destination_lat'), dLon = d('destination_lon');
    return ProblemReport(
      time: DateTime.parse(j['time'] as String),
      position: LatLon(d('lat')!, d('lon')!),
      speedKmh: d('speed_kmh'),
      mode: j['mode'] as String? ?? '',
      destination: j['destination'] as String?,
      destinationPosition: dLat != null && dLon != null ? LatLon(dLat, dLon) : null,
      routeLengthMeters: d('route_length_m'),
      routeSeconds: (j['route_seconds'] as num?)?.toInt(),
      alongMeters: d('along_m'),
      nextInstruction: j['next_instruction'] as String?,
      route: [
        for (final p in (j['route'] as List? ?? const []))
          LatLon(((p as List)[1] as num).toDouble(), (p[0] as num).toDouble()),
      ],
      note: j['note'] as String? ?? '',
    );
  }
}

/// Keeps at most [maxPoints] evenly spaced points, always keeping both ends.
List<LatLon> simplifyRoute(List<LatLon> points, {int maxPoints = 300}) {
  if (points.length <= maxPoints) return List.of(points);
  final step = (points.length - 1) / (maxPoints - 1);
  return [for (var i = 0; i < maxPoints; i++) points[(i * step).round()]];
}

/// Report log stored on the phone (newest first).
class ReportStore {
  static const _key = 'problem_reports_v1';
  static const maxReports = 200;

  Future<List<ProblemReport>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          ProblemReport.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> save(List<ProblemReport> reports) async {
    final kept = reports.take(maxReports).toList();
    await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode([for (final r in kept) r.toJson()]),
    );
  }

  Future<List<ProblemReport>> add(ProblemReport report) async {
    final all = [report, ...await load()];
    await save(all);
    return all;
  }
}

/// Exports reports as GeoJSON: one point per report (with all details) and
/// the route it was on. Opens directly in geojson.io, QGIS, uMap...
String reportsToGeoJson(List<ProblemReport> reports) {
  final features = <Map<String, dynamic>>[];
  for (var i = 0; i < reports.length; i++) {
    final r = reports[i];
    final props = r.toJson()..remove('route');
    props['report'] = i + 1;
    features.add({
      'type': 'Feature',
      'properties': props,
      'geometry': {
        'type': 'Point',
        'coordinates': [r.position.lon, r.position.lat],
      },
    });
    if (r.route.length >= 2) {
      features.add({
        'type': 'Feature',
        'properties': {'report': i + 1, 'kind': 'route', 'mode': r.mode},
        'geometry': {
          'type': 'LineString',
          'coordinates': [
            for (final p in r.route) [p.lon, p.lat],
          ],
        },
      });
    }
  }
  return const JsonEncoder.withIndent(' ').convert({
    'type': 'FeatureCollection',
    'features': features,
  });
}
