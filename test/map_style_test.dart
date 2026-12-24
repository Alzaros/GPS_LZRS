import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/map_style.dart';

void main() {
  for (final night in [false, true]) {
    test('map style is complete (${night ? 'night' : 'day'})', () {
      final style = jsonDecode(MapStyle(night).json()) as Map<String, dynamic>;
      final layers = (style['layers'] as List).cast<Map<String, dynamic>>();
      final ids = [for (final l in layers) l['id'] as String];
      expect(ids.toSet().length, ids.length);
      expect(layers.first['type'], 'background');
      // Bridges over the other roads, buildings over both, names on top.
      expect(ids.indexOf('bridge-service-casing'), greaterThan(ids.indexOf('road-motorway')));
      expect(ids.indexOf('building'), greaterThan(ids.indexOf('bridge-motorway')));
      expect(ids.indexOf('street-name'), greaterThan(ids.indexOf('building')));
      // The fonts saved offline with the "liberty" style, and no other.
      final fonts = {for (final l in layers) ...?((l['layout'] as Map?)?['text-font'] as List?)};
      expect(fonts, {'Noto Sans Regular', 'Noto Sans Bold'});
    });
  }
}
