import 'dart:math' as math;

import 'i18n.dart';

class LatLon {
  final double lat;
  final double lon;
  const LatLon(this.lat, this.lon);

  Map<String, dynamic> toJson() => {'lat': lat, 'lon': lon};
  factory LatLon.fromJson(Map<String, dynamic> j) =>
      LatLon((j['lat'] as num).toDouble(), (j['lon'] as num).toDouble());

  @override
  String toString() => '$lat,$lon';
}

const _earthRadius = 6371000.0;

double _rad(double d) => d * math.pi / 180;

/// Distance in meters between two points (haversine).
double distanceMeters(LatLon a, LatLon b) {
  final dLat = _rad(b.lat - a.lat);
  final dLon = _rad(b.lon - a.lon);
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(_rad(a.lat)) * math.cos(_rad(b.lat)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * _earthRadius * math.asin(math.sqrt(h));
}

/// Direction from [a] to [b] in degrees (0 north, 90 east).
double bearingDegrees(LatLon a, LatLon b) =>
    (math.atan2((b.lon - a.lon) * math.cos(_rad(a.lat)), b.lat - a.lat) * 180 / math.pi + 360) % 360;

/// Projection of a point onto a polyline: distance to the line and
/// distance travelled from the start of the line to the projected point.
class Projection {
  final double distanceToLine;
  final double alongMeters;
  final int segmentIndex;
  const Projection(this.distanceToLine, this.alongMeters, this.segmentIndex);
}

/// With [cumulated] (from [cumulativeDistances]), the distance travelled is
/// measured on it. Without, it is measured at the latitude of [p], which
/// drifts by hundreds of meters on long routes.
/// Only the part between [from] and [to] meters is searched (needs
/// [cumulated]); the distance is infinite when that part is empty.
Projection projectOnPolyline(LatLon p, List<LatLon> line,
    {List<double>? cumulated, double from = 0, double to = double.infinity}) {
  if (line.length < 2) {
    return Projection(line.isEmpty ? double.infinity : distanceMeters(p, line.first), 0, 0);
  }
  // Local equirectangular projection: precise enough at segment scale.
  final cosLat = math.cos(_rad(p.lat));
  double x(LatLon q) => _rad(q.lon) * cosLat * _earthRadius;
  double y(LatLon q) => _rad(q.lat) * _earthRadius;

  var best = double.infinity;
  var bestAlong = 0.0;
  var bestIdx = 0;
  var travelled = 0.0;
  final px = x(p), py = y(p);
  for (var i = 0; i < line.length - 1; i++) {
    if (cumulated != null) {
      if (cumulated[i + 1] < from) continue;
      if (cumulated[i] > to) break;
    }
    final ax = x(line[i]), ay = y(line[i]);
    final bx = x(line[i + 1]), by = y(line[i + 1]);
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    var t = len2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / len2;
    t = t.clamp(0.0, 1.0);
    final cx = ax + t * dx, cy = ay + t * dy;
    final d = math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
    final segLen = cumulated == null ? math.sqrt(len2) : cumulated[i + 1] - cumulated[i];
    if (d < best) {
      best = d;
      bestAlong = (cumulated == null ? travelled : cumulated[i]) + t * segLen;
      bestIdx = i;
    }
    travelled += segLen;
  }
  return Projection(best, bestAlong, bestIdx);
}

/// Cumulative distances along the polyline (same length as [line]).
List<double> cumulativeDistances(List<LatLon> line) {
  final out = <double>[0];
  for (var i = 1; i < line.length; i++) {
    out.add(out.last + distanceMeters(line[i - 1], line[i]));
  }
  return out;
}

String formatDistance(double meters) {
  // Round first so 996 m shows "1,0 km" rather than "1000 m".
  final rounded = (meters / 10).round() * 10;
  if (rounded < 1000) return '$rounded m';
  if (meters < 10000) {
    final km = (meters / 1000).toStringAsFixed(1);
    return '${L10n.en ? km : km.replaceAll('.', ',')} km';
  }
  return '${(meters / 1000).round()} km';
}

String formatDuration(int seconds) {
  final m = (seconds / 60).round();
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')}';
}

/// Part of [line] between [start] and [end] meters from its start, with
/// interpolated end points ([cumulated] from [cumulativeDistances]).
List<LatLon> sliceLine(List<LatLon> line, List<double> cumulated, double start, double end) {
  if (line.length < 2 || end <= start) return const [];
  LatLon at(double d) {
    var i = 1;
    while (i < cumulated.length - 1 && cumulated[i] < d) {
      i++;
    }
    final a = line[i - 1], b = line[i];
    final seg = cumulated[i] - cumulated[i - 1];
    final t = seg <= 0 ? 0.0 : ((d - cumulated[i - 1]) / seg).clamp(0.0, 1.0);
    return LatLon(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t);
  }

  final s = start.clamp(0.0, cumulated.last), e = end.clamp(0.0, cumulated.last);
  if (e <= s) return const [];
  return [
    at(s),
    for (var i = 0; i < line.length; i++)
      if (cumulated[i] > s && cumulated[i] < e) line[i],
    at(e),
  ];
}
