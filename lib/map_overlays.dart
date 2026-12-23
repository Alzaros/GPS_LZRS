import 'dart:math' as math;

import 'package:maplibre_gl/maplibre_gl.dart';

import 'config.dart';
import 'services/danger_zones.dart';

/// What the map shows without any trip: danger areas at the bottom, then
/// jams and closed roads. Routes are drawn above all of it.
class MapOverlays {
  MapOverlays._();

  static const _dangerSource = 'danger-areas';
  static const dangerLayer = 'danger-areas-layer';
  static const _flowLayer = 'traffic-layer';

  /// TomTom's documentation gives both spellings; an absent layer is ignored.
  static const _incidentLayers = ['Traffic incidents flow', 'Traffic incident flow'];

  static List<String> _incidentIds(int i) =>
      ['incident-jam-$i', 'incident-closed-casing-$i', 'incident-closed-$i'];

  static const Map<String, dynamic> _empty = {'type': 'FeatureCollection', 'features': <dynamic>[]};

  // ---------------------------------------------------------- danger areas

  static Future<void> addDangerAreas(MapLibreMapController map, {required bool night}) async {
    final purple = night ? '#CE93D8' : '#8E24AA'; // readable on the dark map
    await map.addGeoJsonSource(_dangerSource, _empty);
    await map.addCircleLayer(
      _dangerSource,
      dangerLayer,
      CircleLayerProperties(
        // `r` is the radius in pixels at zoom 0: it doubles at each zoom, so
        // the area keeps its real size on the ground.
        circleRadius: const [
          'interpolate', ['exponential', 2], ['zoom'],
          0, ['get', 'r'],
          22, ['*', ['get', 'r'], 4194304],
        ],
        circleColor: purple,
        circleOpacity: 0.22,
        circleStrokeColor: purple,
        circleStrokeWidth: 1.5,
        circleStrokeOpacity: 0.6,
        circlePitchAlignment: 'map',
      ),
      minzoom: 9,
      enableInteraction: false,
    );
  }

  static Future<void> setDangerAreas(MapLibreMapController map, List<DangerArea> areas) =>
      map.setGeoJsonSource(_dangerSource, dangerGeoJson(areas));

  static Map<String, dynamic> dangerGeoJson(List<DangerArea> areas) => {
        'type': 'FeatureCollection',
        'features': [
          for (final a in areas)
            {
              'type': 'Feature',
              'properties': {
                // 512-pixel tiles: 78,271.5 m per pixel at zoom 0 on the equator.
                'r': a.radiusMeters / (78271.517 * math.cos(a.center.lat * math.pi / 180)),
              },
              'geometry': {
                'type': 'Point',
                'coordinates': [a.center.lon, a.center.lat],
              },
            },
        ],
      };

  // --------------------------------------------------- jams, closed roads

  static Future<void> addTraffic(MapLibreMapController map, {required bool night}) async {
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
    for (var i = 0; i < _incidentLayers.length; i++) {
      await _addIncidentLayers(map, 'incidents', i, sourceLayer: _incidentLayers[i]);
    }
  }

  /// Web preview: same drawing, simulated incidents.
  static Future<void> addDemoTraffic(MapLibreMapController map, Map<String, dynamic> incidents) async {
    await map.addGeoJsonSource('incidents', incidents);
    await _addIncidentLayers(map, 'incidents', 0);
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

  static Future<void> _addIncidentLayers(MapLibreMapController map, String source, int i,
      {String? sourceLayer}) async {
    final [jam, casing, closed] = _incidentIds(i);
    List<dynamic> width(double far, double near) => [
          'interpolate', ['linear'], ['zoom'], 8, far, 16, near,
        ];
    await map.addLineLayer(
      source,
      jam,
      LineLayerProperties(
        lineColor: const [
          'match', ['get', 'magnitude'],
          1, '#FB8C00',
          2, '#E53935',
          3, '#8E0000',
          '#E53935',
        ],
        lineWidth: width(2, 6),
        lineCap: 'round',
        lineJoin: 'round',
      ),
      sourceLayer: sourceLayer,
      filter: ['all', _hasCategory(6), ['!', _hasCategory(8)]],
      enableInteraction: false,
    );
    // Closed: red and white barrier stripes, unlike any jam colour.
    await map.addLineLayer(
      source,
      casing,
      LineLayerProperties(lineColor: '#B71C1C', lineWidth: width(4, 10), lineJoin: 'round'),
      sourceLayer: sourceLayer,
      filter: _hasCategory(8),
      enableInteraction: false,
    );
    await map.addLineLayer(
      source,
      closed,
      LineLayerProperties(
        lineColor: '#FFFFFF',
        lineWidth: width(2.5, 7),
        lineDasharray: const [0.8, 2.2],
      ),
      sourceLayer: sourceLayer,
      filter: _hasCategory(8),
      enableInteraction: false,
    );
  }
}
