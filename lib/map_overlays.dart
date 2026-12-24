import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_gl/maplibre_gl.dart';

import 'config.dart';
import 'geo.dart';
import 'look.dart';

/// What the map shows without any trip: danger zones at the bottom, then
/// jams and closed roads. Routes are drawn above all of it.
class MapOverlays {
  MapOverlays._();

  static const _dangerSource = 'danger-zones';
  static const _dangerLayer = 'danger-zones-layer';
  static const _dangerStripes = 'danger-zones-stripes';
  static const dangerColor = '#8E24AA';

  /// Dash pattern, in line widths: purple over a red jam.
  static const stripes = [0.4, 0.4];
  static const _flowLayer = 'traffic-layer';

  /// TomTom's documentation gives both spellings; an absent layer is ignored.
  static const _incidentLayers = ['Traffic incidents flow', 'Traffic incident flow'];

  static List<String> _incidentIds(int i) =>
      ['incident-jam-$i', 'incident-closed-casing-$i', 'incident-closed-$i', 'incident-closed-short-$i', 'incident-closed-cross-$i'];

  static const _crossImage = 'closed-cross';

  /// Black cross edged in white, drawn here to need no image file.
  static Future<void> _addCrossImage(MapLibreMapController map) async {
    const size = 48.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final (color, width) in const [(ui.Color(0xFFFFFFFF), 16.0), (ui.Color(0xFF000000), 9.0)]) {
      final paint = ui.Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = ui.StrokeCap.round;
      canvas.drawLine(const ui.Offset(10, 10), const ui.Offset(size - 10, size - 10), paint);
      canvas.drawLine(const ui.Offset(size - 10, 10), const ui.Offset(10, size - 10), paint);
    }
    final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await map.addImage(_crossImage, png!.buffer.asUint8List(), false, 2); // 24 points wide
  }

  static const Map<String, dynamic> _empty = {'type': 'FeatureCollection', 'features': <dynamic>[]};

  // ---------------------------------------------------------- danger zones

  static Future<void> addDangerZones(MapLibreMapController map) async {
    await map.addGeoJsonSource(_dangerSource, _empty);
    await _addDangerLayer(map, _dangerLayer);
  }

  /// [dashes]: purple dashes put over the jams, invisible on the zone itself:
  /// red and purple alternate only where both overlap.
  static Future<void> _addDangerLayer(MapLibreMapController map, String id, {List<double>? dashes}) =>
      map.addLineLayer(
        _dangerSource,
        id,
        LineLayerProperties(
          lineColor: dangerColor,
          // Always wider than a jam or a closed road, which are drawn above.
          lineWidth: const ['interpolate', ['linear'], ['zoom'], 8, 5, 16, 14],
          lineCap: dashes == null ? 'round' : 'butt',
          lineJoin: 'round',
          lineDasharray: dashes,
        ),
        minzoom: 8,
        enableInteraction: false,
      );

  /// Without a TomTom key there are no jams, hence no stripes: a missing
  /// layer is skipped.
  static Future<void> setDangerVisible(MapLibreMapController map, bool visible) =>
      map.setLayersVisibility([_dangerLayer, _dangerStripes], visible);

  static Future<void> setDangerZones(MapLibreMapController map, List<List<LatLon>> zones) =>
      map.setGeoJsonSource(_dangerSource, {
        'type': 'FeatureCollection',
        'features': [
          for (final z in zones)
            {
              'type': 'Feature',
              'properties': <String, dynamic>{},
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  for (final p in z) [p.lon, p.lat],
                ],
              },
            },
        ],
      });

  // --------------------------------------------------- jams, closed roads

  static Future<void> addTraffic(MapLibreMapController map, {required bool night}) async {
    await _addCrossImage(map);
    await map.addSource(
      'traffic',
      RasterSourceProperties(
        tiles: [Config.trafficTiles(night)],
        tileSize: 256,
        attribution: '© TomTom',
      ),
    );
    await map.addRasterLayer('traffic', _flowLayer, const RasterLayerProperties(rasterOpacity: 0.85));
    await map.addSource(
      'incidents',
      VectorSourceProperties(tiles: [Config.incidentTiles], minzoom: 5, maxzoom: 14, attribution: '© TomTom'),
    );
    await _addIncidents(map, _incidentLayers);
  }

  /// Web preview: same drawing, simulated incidents.
  static Future<void> addDemoTraffic(MapLibreMapController map, Map<String, dynamic> incidents) async {
    await _addCrossImage(map);
    await map.addGeoJsonSource('incidents', incidents);
    await _addIncidents(map, const [null]);
  }

  /// Jams, then the stripes over them, then closed roads on top.
  static Future<void> _addIncidents(MapLibreMapController map, List<String?> sourceLayers) async {
    for (final (i, layer) in sourceLayers.indexed) {
      await _addJamLayer(map, 'incidents', i, sourceLayer: layer);
    }
    await _addDangerLayer(map, _dangerStripes, dashes: stripes);
    for (final (i, layer) in sourceLayers.indexed) {
      await _addClosedLayers(map, 'incidents', i, sourceLayer: layer);
    }
  }

  static Future<void> setTrafficVisible(MapLibreMapController map, bool visible, {bool demo = false}) async {
    if (!demo) await map.setLayerVisibility(_flowLayer, visible);
    for (var i = 0; i < (demo ? 1 : _incidentLayers.length); i++) {
      for (final id in _incidentIds(i)) {
        await map.setLayerVisibility(id, visible);
      }
    }
  }

  /// `icon_category` is a cluster's own category, `icon_category_N` those of
  /// the incidents of one road (6 jam, 8 road closed).
  static List<dynamic> _hasCategory(int category) => [
        'any',
        for (final key in const ['icon_category', 'icon_category_0', 'icon_category_1', 'icon_category_2'])
          ['==', ['get', key], category],
      ];

  static List<dynamic> _width(double far, double near) => [
        'interpolate', ['linear'], ['zoom'], 8, far, 16, near,
      ];

  static Future<void> _addJamLayer(MapLibreMapController map, String source, int i, {String? sourceLayer}) async {
    await map.addLineLayer(
      source,
      _incidentIds(i).first,
      LineLayerProperties(
        lineColor: const [
          'match', ['get', 'magnitude'],
          1, '#F2726A', // orange belongs to the interface
          2, '#E53935',
          3, '#8E0000',
          '#E53935',
        ],
        lineWidth: _width(2, 6),
        lineCap: 'round',
        lineJoin: 'round',
      ),
      sourceLayer: sourceLayer,
      filter: ['all', _hasCategory(6), ['!', _hasCategory(8)]],
      enableInteraction: false,
    );
  }

  /// Closed: a black line crossed out all along, edged in white for the dark
  /// map.
  static Future<void> _addClosedLayers(MapLibreMapController map, String source, int i, {String? sourceLayer}) async {
    final [_, casing, closed, shortCross, cross] = _incidentIds(i);
    await map.addLineLayer(
      source,
      casing,
      LineLayerProperties(lineColor: '#FFFFFF', lineWidth: _width(4, 9), lineCap: 'round', lineJoin: 'round'),
      sourceLayer: sourceLayer,
      filter: _hasCategory(8),
      enableInteraction: false,
    );
    await map.addLineLayer(
      source,
      closed,
      LineLayerProperties(lineColor: '#000000', lineWidth: _width(2.5, 6), lineCap: 'round', lineJoin: 'round'),
      sourceLayer: sourceLayer,
      filter: _hasCategory(8),
      enableInteraction: false,
    );
    // Crosses along the line, and one at the start of each piece for those
    // too short to hold one. Collisions keep them apart: the layer added last
    // (along the line) goes first.
    for (final (id, placement) in [(shortCross, 'point'), (cross, 'line')]) {
      await map.addSymbolLayer(
        source,
        id,
        SymbolLayerProperties(
          iconImage: _crossImage,
          iconSize: const ['interpolate', ['linear'], ['zoom'], 8, 0.5, 16, 0.9],
          iconPadding: 5,
          symbolPlacement: placement,
          symbolSpacing: 60,
        ),
        sourceLayer: sourceLayer,
        filter: _hasCategory(8),
        enableInteraction: false,
      );
    }
  }
}

/// The car on the map: the arrow of the app icon on a round ground, 46 points
/// wide at 3 pixels per point. PNG.
Future<Uint8List> carImage({required bool night}) async {
  const size = 138.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  const centre = ui.Offset(size / 2, size / 2);
  canvas.drawCircle(centre, 62, ui.Paint()..color = night ? const ui.Color(0xFF212121) : const ui.Color(0xFFFFFFFF));
  canvas.drawCircle(
    centre,
    62,
    ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 7
      ..color = Look.orange,
  );
  for (final (side, color) in const [(-1, ui.Color(0xFFE65100)), (1, Look.orange)]) {
    canvas.drawPath(
      ui.Path()
        ..moveTo(size / 2, 23)
        ..lineTo(size / 2 + side * 38, 103)
        ..lineTo(size / 2, 85)
        ..close(),
      ui.Paint()..color = color,
    );
  }
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}
