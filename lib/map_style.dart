import 'dart:convert';

/// Our own look for the map, like a sand-coloured scale model: few details,
/// wide rounded roads, low buildings standing up, calm water and parks.
///
/// Same OpenFreeMap tiles and fonts as the "liberty" style (OpenStreetMap
/// data, OpenMapTiles schema): what is saved offline for it serves here too.
class MapStyle {
  final bool night;
  const MapStyle(this.night);

  String get ground => night ? '#2B2A2E' : '#F5EEE2';
  String get town => night ? '#302E32' : '#EFE5D5';
  String get park => night ? '#35402F' : '#D3E5B2';
  String get wood => night ? '#303B2B' : '#BFD89C';
  String get water => night ? '#24424E' : '#A6DAE4';
  String get casing => night ? '#1F1E21' : '#CDBB9E';
  String get road => night ? '#55525A' : '#FFFFFF';
  String get mainRoad => night ? '#726D74' : '#FFFFFF';
  String get motorway => night ? '#8A8079' : '#FFF3D6';
  String get motorwayCasing => night ? '#1F1E21' : '#D9BF93';
  String get rail => night ? '#4A474D' : '#CFC3B2';
  String get lowBuilding => night ? '#45403F' : '#F1DEC6';
  String get highBuilding => night ? '#6B574A' : '#E3B48C';
  String get text => night ? '#E6DCD0' : '#6B5B49';
  String get halo => night ? '#1F1E21' : '#FFFAF2';
  String get waterText => night ? '#9CC3D0' : '#3F7F8E';

  /// The trip: blue, whatever the time of day.
  String get route => night ? '#4DA3FF' : '#1E7BFF';
  String get routeCasing => night ? '#0A2F78' : '#0B47B0';
  String get otherRoute => night ? '#8D8894' : '#A3A9B3';

  static const _regular = ['Noto Sans Regular'], _bold = ['Noto Sans Bold'];
  static const _name = [
    'coalesce', ['get', 'name:fr'], ['get', 'name:latin'], ['get', 'name'],
  ];

  static List<dynamic> _zoom(List<num> stops, {double base = 1}) => [
        'interpolate', base == 1 ? ['linear'] : ['exponential', base], ['zoom'], ...stops,
      ];

  /// Building height on the map: lower than in reality, not to hide the
  /// streets behind them.
  static const heightScale = 0.55;

  List<dynamic> buildingColor(List<dynamic> height) => [
        'interpolate', ['linear'], height, 4, lowBuilding, 26, highBuilding,
      ];

  /// Road classes from the widest to the narrowest, with their width at
  /// zooms 6, 10, 13, 16 and 18, and the zoom they appear at.
  static const _roads = [
    (id: 'motorway', classes: ['motorway'], widths: [1.4, 3.0, 5.5, 15.0, 44.0], from: 5.0),
    (id: 'trunk', classes: ['trunk'], widths: [0.8, 2.0, 4.5, 14.0, 40.0], from: 6.0),
    (id: 'primary', classes: ['primary'], widths: [0.4, 1.6, 4.0, 14.0, 40.0], from: 7.0),
    (id: 'secondary', classes: ['secondary'], widths: [0.2, 1.1, 3.4, 12.5, 36.0], from: 9.0),
    (id: 'tertiary', classes: ['tertiary'], widths: [0.1, 0.7, 2.6, 11.0, 32.0], from: 10.0),
    (id: 'minor', classes: ['minor', 'busway'], widths: [0.1, 0.3, 1.4, 7.5, 24.0], from: 12.5),
    (id: 'service', classes: ['service'], widths: [0.0, 0.1, 0.5, 4.0, 13.0], from: 14.5),
  ];

  static List<dynamic> _width(List<double> w, {double scale = 1, double extra = 0}) => _zoom([
        for (final (i, z) in const [6, 10, 13, 16, 18].indexed) ...[z, w[i] * scale + (i == 0 ? extra / 2 : extra)],
      ], base: 1.5);

  Map<String, dynamic> _road(String id, List<dynamic> filter, String color, List<dynamic> width, double from,
          {bool butt = false, double opacity = 1}) =>
      {
        'id': id,
        'type': 'line',
        'source': 'map',
        'source-layer': 'transportation',
        'minzoom': from,
        'filter': filter,
        'layout': {'line-cap': butt ? 'butt' : 'round', 'line-join': 'round'},
        'paint': {'line-color': color, 'line-width': width, if (opacity < 1) 'line-opacity': opacity},
      };

  /// All the roads that are ([bridge]) or are not on a bridge: every casing
  /// first, then the narrow roads and the wide ones on top.
  List<Map<String, dynamic>> _roadLayers({required bool bridge}) {
    final prefix = bridge ? 'bridge' : 'road';
    List<dynamic> filter(List<String> classes, bool ramp) => [
          'all',
          ['match', ['get', 'class'], classes, true, false],
          [bridge ? '==' : '!=', ['get', 'brunnel'], 'bridge'],
          [ramp ? '==' : '!=', ['get', 'ramp'], 1],
        ];
    final layers = <Map<String, dynamic>>[];
    for (final casing in [true, false]) {
      for (final r in _roads.reversed) {
        final big = r.id == 'motorway' || r.id == 'trunk';
        final color = switch (r.id) {
          _ when casing => big ? motorwayCasing : this.casing,
          'motorway' || 'trunk' => motorway,
          'primary' || 'secondary' => mainRoad,
          _ => road,
        };
        for (final ramp in [true, false]) {
          layers.add(_road(
            '$prefix-${r.id}${ramp ? '-ramp' : ''}${casing ? '-casing' : ''}',
            filter(r.classes, ramp),
            color,
            _width(r.widths, scale: ramp ? 0.6 : 1, extra: casing ? 2 : 0),
            ramp && r.from < 11 ? 11 : r.from,
            butt: casing && bridge,
          ));
        }
      }
    }
    return layers;
  }

  Map<String, dynamic> _fill(String id, String layer, String color, {List<dynamic>? filter, num? minzoom, num? maxzoom}) => {
        'id': id,
        'type': 'fill',
        'source': 'map',
        'source-layer': layer,
        'minzoom': ?minzoom,
        'maxzoom': ?maxzoom,
        'filter': ?filter,
        'paint': {'fill-color': color},
      };

  static List<dynamic> _class(List<String> classes) => ['match', ['get', 'class'], classes, true, false];

  Map<String, dynamic> _place(String id, List<String> classes, List<num> sizes,
          {num? minzoom, num? maxzoom, bool bold = false}) =>
      {
        'id': id,
        'type': 'symbol',
        'source': 'map',
        'source-layer': 'place',
        'minzoom': ?minzoom,
        'maxzoom': ?maxzoom,
        'filter': _class(classes),
        'layout': {
          'text-field': _name,
          'text-font': bold ? _bold : _regular,
          'text-size': _zoom(sizes),
          'text-max-width': 8,
          'text-padding': 6,
          'symbol-sort-key': ['coalesce', ['get', 'rank'], 99],
        },
        'paint': _textPaint(text),
      };

  Map<String, dynamic> _textPaint(String color) =>
      {'text-color': color, 'text-halo-color': halo, 'text-halo-width': 1.8};

  List<Map<String, dynamic>> _layers() => [
        {
          'id': 'ground',
          'type': 'background',
          'paint': {'background-color': ground},
        },
        _fill('built-up', 'landuse', town,
            filter: _class(['residential', 'suburb', 'neighbourhood', 'commercial', 'industrial', 'retail'])),
        _fill('grass', 'landcover', park, filter: _class(['grass', 'wetland']), minzoom: 9),
        _fill('wood', 'landcover', wood, filter: _class(['wood'])),
        _fill('green-use', 'landuse', park, filter: _class(['cemetery', 'pitch', 'stadium', 'zoo']), minzoom: 11),
        {
          'id': 'river',
          'type': 'line',
          'source': 'map',
          'source-layer': 'waterway',
          'filter': ['!=', ['get', 'brunnel'], 'tunnel'],
          'layout': {'line-cap': 'round', 'line-join': 'round'},
          'paint': {'line-color': water, 'line-width': _zoom([9, 0.6, 13, 1.6, 17, 6], base: 1.4)},
        },
        _fill('water', 'water', water, filter: ['!=', ['get', 'brunnel'], 'tunnel']),
        {
          'id': 'runway',
          'type': 'line',
          'source': 'map',
          'source-layer': 'aeroway',
          'minzoom': 11,
          'filter': _class(['runway', 'taxiway']),
          'paint': {
            'line-color': casing,
            'line-width': _zoom([11, 2, 16, 22], base: 1.5),
          },
        },
        {
          'id': 'ferry',
          'type': 'line',
          'source': 'map',
          'source-layer': 'transportation',
          'filter': _class(['ferry']),
          'paint': {'line-color': waterText, 'line-width': 1.4, 'line-dasharray': [3, 3]},
        },
        {
          'id': 'rail',
          'type': 'line',
          'source': 'map',
          'source-layer': 'transportation',
          'minzoom': 11,
          'filter': _class(['rail']),
          'paint': {'line-color': rail, 'line-width': _zoom([11, 0.8, 16, 2.4])},
        },
        {
          'id': 'path',
          'type': 'line',
          'source': 'map',
          'source-layer': 'transportation',
          'minzoom': 15.5,
          'filter': _class(['path', 'track']),
          'layout': {'line-cap': 'round'},
          'paint': {'line-color': road, 'line-width': _zoom([15, 0.8, 18, 3]), 'line-opacity': 0.7},
        },
        ..._roadLayers(bridge: false),
        ..._roadLayers(bridge: true),
        {
          'id': 'building',
          'type': 'fill-extrusion',
          'source': 'map',
          'source-layer': 'building',
          'minzoom': 14,
          'filter': ['!=', ['get', 'hide_3d'], true],
          'paint': {
            'fill-extrusion-color': buildingColor(['coalesce', ['get', 'render_height'], 5]),
            'fill-extrusion-height': ['*', heightScale, ['coalesce', ['get', 'render_height'], 5]],
            'fill-extrusion-base': ['*', heightScale, ['coalesce', ['get', 'render_min_height'], 0]],
            'fill-extrusion-vertical-gradient': true,
          },
        },
        {
          'id': 'water-name',
          'type': 'symbol',
          'source': 'map',
          'source-layer': 'water_name',
          'minzoom': 9,
          'filter': ['==', ['geometry-type'], 'Point'],
          'layout': {'text-field': _name, 'text-font': _regular, 'text-size': 13, 'text-max-width': 6},
          'paint': _textPaint(waterText),
        },
        {
          'id': 'river-name',
          'type': 'symbol',
          'source': 'map',
          'source-layer': 'waterway',
          'minzoom': 12,
          'filter': ['!=', ['get', 'brunnel'], 'tunnel'],
          'layout': {
            'text-field': _name,
            'text-font': _regular,
            'text-size': 13,
            'symbol-placement': 'line',
            'symbol-spacing': 500,
          },
          'paint': _textPaint(waterText),
        },
        {
          'id': 'street-name',
          'type': 'symbol',
          'source': 'map',
          'source-layer': 'transportation_name',
          'minzoom': 13.5,
          'filter': _class(['trunk', 'primary', 'secondary', 'tertiary', 'minor']),
          'layout': {
            'text-field': _name,
            'text-font': _regular,
            'text-size': _zoom([14, 12, 17, 15.5]),
            'symbol-placement': 'line',
            'symbol-spacing': 420,
            'text-padding': 12,
          },
          'paint': _textPaint(text),
        },
        // Road numbers (A10, N11, D 129), upright.
        for (final (cls, from) in const [
          ('tertiary', 12.5),
          ('secondary', 11.5),
          ('primary', 10.0),
          ('trunk', 8.0),
          ('motorway', 8.0),
        ])
          {
            'id': '$cls-number',
            'type': 'symbol',
            'source': 'map',
            'source-layer': 'transportation_name',
            'minzoom': from,
            'filter': ['all', ['has', 'ref'], ['==', ['get', 'class'], cls]],
            'layout': {
              'text-field': ['get', 'ref'],
              'text-font': _bold,
              'text-size': 12.5,
              'symbol-placement': 'line',
              'symbol-spacing': 450,
              'text-rotation-alignment': 'viewport',
              'text-pitch-alignment': 'viewport',
              'text-padding': 16,
            },
            'paint': {..._textPaint(text), 'text-halo-width': 2.4},
          },
        _place('hamlet', ['hamlet', 'suburb', 'quarter', 'neighbourhood', 'isolated_dwelling'], [12, 12, 15, 14],
            minzoom: 12.5, maxzoom: 16),
        _place('village', ['village'], [9, 11.5, 13, 15], minzoom: 9, maxzoom: 15.5),
        _place('town', ['town'], [7, 11.5, 13, 18], minzoom: 7, maxzoom: 15.5, bold: true),
        _place('city', ['city'], [5, 12, 12, 22], minzoom: 4, maxzoom: 15, bold: true),
      ];

  /// Style document for the map widget, which accepts it as is.
  String json() => jsonEncode({
        'version': 8,
        'name': night ? 'Maquette night' : 'Maquette day',
        'sources': {
          'map': {'type': 'vector', 'url': 'https://tiles.openfreemap.org/planet'},
        },
        'glyphs': 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
        'light': {
          'anchor': 'viewport',
          'position': [1.3, 215, 35],
          'intensity': 0.42,
          'color': '#ffffff',
        },
        'layers': _layers(),
      });
}
