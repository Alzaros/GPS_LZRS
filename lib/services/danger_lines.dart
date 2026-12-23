import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../geo.dart';

/// Every danger zone of the country as a line along its road, for the map
/// without a trip (made by tool/danger/build_danger_lines.py).
///
/// Zones have the legal length and hold their camera at a random place that
/// the file does not give.
class DangerLines {
  DangerLines._();

  static Future<List<List<LatLon>>> load() async =>
      parse(jsonDecode(await rootBundle.loadString('assets/danger_lines.json', cache: false)) as Map<String, dynamic>);

  /// Lines are [lon, lat, then differences from the previous point...], in
  /// 1e-5 degree.
  static List<List<LatLon>> parse(Map<String, dynamic> json) => [
        for (final flat in (json['lines'] as List).cast<List>())
          () {
            var lon = 0, lat = 0;
            return [
              for (var i = 0; i + 1 < flat.length; i += 2)
                LatLon((lat += flat[i + 1] as int) / 1e5, (lon += flat[i] as int) / 1e5),
            ];
          }(),
      ];
}
