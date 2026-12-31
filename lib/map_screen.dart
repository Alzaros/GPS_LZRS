import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'config.dart';
import 'demo.dart';
import 'demo_roads.dart';
import 'drive_camera.dart';
import 'geo.dart';
import 'i18n.dart';
import 'maneuver_arrow.dart';
import 'look.dart';
import 'map_overlays.dart';
import 'map_style.dart';
import 'navigation.dart';
import 'offline_maps_tile.dart';
import 'road_marks.dart';
import 'route_line.dart';
import 'services/driving_pace.dart';
import 'services/favorites.dart';
import 'services/geocoding.dart';
import 'services/offline_routing.dart';
import 'services/road_marks.dart';
import 'services/routing.dart';
import 'services/safe_error.dart';
import 'services/alert_sound.dart';
import 'services/danger_lines.dart';
import 'services/danger_zones.dart';
import 'services/offline_auto.dart';
import 'services/offline_maps.dart';
import 'services/signals.dart';
import 'services/tolls.dart';
import 'services/traffic_jams.dart';
import 'services/trip_legs.dart';
import 'services/trip_store.dart';
import 'services/trip_watch.dart';
import 'tomtom_key_dialog.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  final _jams = TrafficJamsService();
  final _engine = Demo.enabled ? null : OfflineRouter();
  late final _routing = RoutingService(null, SignalsService(), _engine, _jams, _tollSaver);

  /// For a new destination looked up during a trip: a RoutingService handles
  /// one request at a time, and the trip keeps using its own.
  late final _nextRouting = RoutingService(null, SignalsService(), _engine, _jams, _tollSaver);
  DemoDriver? _demoDriver;
  Timer? _demoTimer;
  final _geocoding = GeocodingService();
  final _favoritesStore = FavoritesStore();
  final _settings = SettingsStore();
  final _dangerZones = DangerZoneService();
  final _offlineAuto = OfflineAutoService();
  final _tollSaver = TollSaverService();

  // Péage malin: suggested automatically on toll routes, the user accepts or
  // ignores it for this trip.
  bool _tollSaverOn = false; // accepted
  bool _tollDismissed = false;
  TollPlan? _tollPlan;
  final Set<int> _tollAlerted = {};
  StreamSubscription<bool>? _wifiSub;
  final _alertSound = AlertSound();

  /// Camera wanted while following the car, and how many more times it may be
  /// sent: each GPS fix moves the map and can cut a zoom or a tilt short.
  DriveView? _driveView;
  int _cameraTries = 0;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _recentStore = RecentStore();
  List<Place> _recent = [];

  MapLibreMapController? _map;
  bool _styleReady = false;
  bool _autoNight = Config.isNight(DateTime.now());
  String _themeMode = 'auto'; // auto | light | dark

  bool get _night => switch (_themeMode) {
    'light' => false,
    'dark' => true,
    _ => _autoNight,
  };
  Timer? _nightTimer;

  LatLon? _position;
  double? _speedKmh;

  /// Direction of travel in degrees, null when too slow to be known.
  double? _heading;
  String? _offlineStatus;
  StreamSubscription<Position>? _positionSub;

  // Settings
  RouteMode _mode = RouteMode.normal;
  int _detourPercent = Config.defaultDetourPercent;
  bool _threeD = true;
  bool _trafficLayer = true;
  bool _dangerLayer = true;
  bool _tollAware = true;

  /// HTTP code when TomTom refuses the traffic tiles of the map.
  int? _trafficRefusal;

  /// Changes when the TomTom key does: the map is rebuilt with the new tiles.
  int _mapRevision = 0;

  // Search and favourites
  List<Place> _results = [];
  List<Place> _favorites = [];
  Timer? _debounce;

  // Route
  Place? _destination;

  /// Stops before the destination, in order. While driving, those not reached
  /// yet: the last ones of the route's. Replaced, never changed in place: a
  /// calculation made for another list is dropped.
  List<Place> _stops = const [];

  /// Before departure: the search field is picking a stop.
  bool _addingStop = false;
  RoutePlan? _plan;
  int _routeRequest = 0;

  /// Per-trip options (unticked for each new destination).
  /// Tolls and ferries choices apply to both modes.
  Map<RouteMode, RouteAvoid> _avoids = _defaultAvoids();
  RouteAvoid get _avoid => _avoids[_mode] ?? const RouteAvoid();

  static Map<RouteMode, RouteAvoid> _defaultAvoids() => {
        RouteMode.normal: const RouteAvoid(),
        RouteMode.chill: const RouteAvoid(),
      };

  /// Both modes' plans (3 routes each) computed before departure, so the
  /// mode buttons switch instantly.
  Map<RouteMode, RoutePlan> _plans = const {};
  bool _searching = false;
  String? _searchMessage;
  bool _loading = false;

  /// While loading: the chosen mode is ready, the other is not.
  bool _firstShown = false;
  String? _error;

  // Navigation
  bool _navigating = false;
  // False once the driver pans the map while navigating: the camera stops
  // following the car until "Recentrer" is tapped.
  bool _following = true;
  GuidanceState? _guidance;
  /// Route that [_guidance] was measured on, and how much of it is behind
  /// the car (no longer drawn).
  RouteResult? _guidedRoute;
  double _drivenMeters = 0;
  RouteLineCut? _drawnCut;
  bool _redrawAll = false;
  bool _linesDirty = false;
  bool _drawingLines = false;
  Timer? _rerouteTimer;
  int _offRouteCount = 0;
  bool _rerouting = false;

  /// What the search under way is for, and whether something happened since
  /// (mode changed, road left) that calls for a new one right after it.
  ({bool force, RouteMode mode})? _reroutingFor;
  bool _rerouteAgain = false;

  /// Last search for another route, and the traffic delay on ours then.
  DateTime? _searchedAt;
  int _searchedDelay = 0;

  /// No new offer before this time once the driver has ignored one.
  DateTime? _offersMutedUntil;

  /// Chill: latest arrival accepted at departure (slider included).
  DateTime? _latestArrival;
  bool _quotaTold = false;
  // Alerts already given, keyed by distance to the destination (m) so they
  // survive the periodic traffic refresh, which recomputes the route from
  // the current position and shifts every along-route offset.
  final List<double> _alertedJams = [];
  List<DangerZone> _zones = const [];
  bool _zonesReady = false;
  final List<double> _alertedZones = [];
  /// Danger-zone banner ("dans 450 m" / "encore 1,2 km"), null when no
  /// zone is near. Stays up from 500 m before the zone to its end.
  String? _zoneText;
  String? _alertText;
  Timer? _alertTimer;
  RoutePlan?
  _proposal; // faster route found while driving, waiting for the user
  Timer? _proposalTimer;

  /// Search opened during a trip, then the destination picked in it with its
  /// route (null while computed). The trip goes on until the driver confirms.
  bool _tripSearch = false;
  Place? _nextDestination;
  RoutePlan? _nextPlan;
  String? _nextError;

  /// While driving: a new route must replace all legs (mode changed), or it
  /// comes from a stop taken out of the trip.
  bool _replanAll = false;
  bool _stopRemoved = false;

  /// Where the last stop was reached, and how long the car had not moved
  /// before the last GPS fix.
  LatLon? _lastStopAt;
  Duration _still = Duration.zero;
  DateTime? _navStart;
  int _plannedSeconds = 0;

  /// Learns the driver's own pace; [_fixTime] is the time of the last GPS fix.
  final _paceRecorder = PaceRecorder();
  DateTime? _fixTime;

  /// Roads rated pretty or dull by the driver, in Chill.
  final _roadMarks = RoadMarkStore();
  final _trail = DrivenTrail();
  double _fixAccuracy = 0;

  // The trip is kept on the phone while it lasts. Found again at startup,
  // it was cut short: [_interrupted] is offered until the driver answers.
  final _tripStore = TripStore();
  final _tripWatch = TripWatch();
  Timer? _keepTripTimer;
  SavedTrip? _interrupted;
  bool _resuming = false;
  String? _resumeError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSettings();
    // Alerts mix with music and keep playing when the phone is locked; the
    // music is lowered during the beep only.
    _alertSound.init();
    _startLocation();
    // Automatic day/night switch.
    _nightTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      final n = Config.isNight(DateTime.now(), _position);
      if (n != _autoNight) setState(() => _autoNight = n);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionSub?.cancel();
    _rerouteTimer?.cancel();
    _keepTripTimer?.cancel();
    _nightTimer?.cancel();
    _offlineTimer?.cancel();
    _demoTimer?.cancel();
    _debounce?.cancel();
    _wifiSub?.cancel();
    _alertSound.dispose();
    _proposalTimer?.cancel();
    _alertTimer?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final mode = RouteMode.fromName(await _settings.routeMode());
    final detour = await _settings.detourPercent(Config.defaultDetourPercent);
    final traffic = await _settings.trafficLayer();
    final danger = await _settings.dangerLayer();
    final tollAware = await _settings.tollAware();
    final threeD = await _settings.map3d();
    final themeMode = await _settings.themeMode();
    final favs = await _favoritesStore.load();
    final recent = await _recentStore.load();
    final interrupted = await _tripStore.interrupted(DateTime.now());
    if (!mounted) return;
    setState(() {
      if (_destination == null) _interrupted = interrupted;
      _mode = mode;
      _detourPercent = detour;
      _trafficLayer = traffic;
      _dangerLayer = danger;
      _tollAware = tollAware;
      _threeD = threeD;
      _themeMode = themeMode;
      _favorites = favs;
      _recent = recent;
    });
    _searchFocus.addListener(() {
      if (mounted) setState(() {});
    });
    if (!_navigating) _tripWatch.stop(); // the card says it from now on
    _checkInterrupted();
    if (Demo.enabled) return; // no Wi-Fi to follow in the web preview
    _runOfflineAuto();
    _wifiSub = _offlineAuto.wifiChanges.listen((wifi) {
      if (wifi) _runOfflineAuto();
    });
  }

  // ---------------------------------------------------------------- Position

  Future<void> _startLocation() async {
    if (Demo.enabled) {
      _startDemoLocation();
      return;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      setState(
        () => _error =
            tr('Autorise la localisation dans Réglages pour utiliser le GPS.',
                'Allow location access in Settings to use the GPS.'),
      );
      return;
    }
    if (mounted) await _listenPosition();
  }

  /// Location was refused, then allowed in Settings: start when coming back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !Demo.enabled && _positionSub == null && !_listening) {
      _resumeLocation();
    }
  }

  Future<void> _resumeLocation() async {
    final perm = await Geolocator.checkPermission();
    if (!mounted || (perm != LocationPermission.whileInUse && perm != LocationPermission.always)) return;
    setState(() => _error = null);
    await _listenPosition();
  }

  bool _listening = false;

  /// (Re)starts the GPS stream. Only a trip keeps it running in the
  /// background (locked screen, other app in front), so guidance and alerts
  /// continue; otherwise iOS stops the GPS with the app and saves battery.
  Future<void> _listenPosition() async {
    if (Demo.enabled || _listening) return;
    _listening = true;
    try {
      bool trip;
      do {
        trip = _navigating;
        await _positionSub?.cancel();
        _positionSub = null;
        if (!mounted) return;
        _positionSub = Geolocator.getPositionStream(
          locationSettings: AppleSettings(
            accuracy: trip ? LocationAccuracy.bestForNavigation : LocationAccuracy.best,
            distanceFilter: 5,
            activityType: ActivityType.automotiveNavigation,
            pauseLocationUpdatesAutomatically: !trip,
            allowBackgroundLocationUpdates: trip,
            showBackgroundLocationIndicator: trip,
          ),
        ).listen(_onPosition, onError: (Object e) => debugPrint('GPS: $e'));
      } while (trip != _navigating); // started or stopped meanwhile
    } finally {
      _listening = false;
    }
  }

  /// Web preview: the car starts in Bordeaux and drives along the route.
  void _startDemoLocation() {
    var pos = Demo.start;
    var heading = 0.0;
    void emit(double speedMs) => _onPosition(Position(
          latitude: pos.lat,
          longitude: pos.lon,
          timestamp: DateTime.now(),
          accuracy: 5,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: heading,
          headingAccuracy: 0,
          speed: speedMs,
          speedAccuracy: 0,
        ));
    WidgetsBinding.instance.addPostFrameCallback((_) => emit(0));
    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final d = _demoDriver;
      if (!_navigating || d == null) return;
      (pos, heading) = d.step(1);
      emit(Demo.speedMs);
      _drawDemoCar();
      if (_following) {
        _map?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(pos.lat, pos.lon),
              zoom: _driveView?.zoom ?? 16,
              tilt: _driveView?.tilt ?? 0,
              bearing: heading,
            ),
          ),
          duration: const Duration(milliseconds: 900),
        );
      }
    });
  }

  /// The car's arrow, drawn by hand in the preview (no GPS puck on the web).
  Future<void> _drawDemoCar() async {
    final p = _position;
    if (!Demo.enabled || p == null || !_styleReady) return;
    await _map?.setGeoJsonSource('demo-car', {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': {'heading': _heading ?? 0},
          'geometry': {'type': 'Point', 'coordinates': [p.lon, p.lat]},
        },
      ],
    });
  }

  void _onPosition(Position p) {
    final first = _position == null;
    _position = LatLon(p.latitude, p.longitude);
    final still = _fixTime == null ? Duration.zero : p.timestamp.difference(_fixTime!);
    _fixTime = p.timestamp;
    _fixAccuracy = p.accuracy;
    // The GPS says nothing while the car is parked: a break is not taken from
    // Chill's time allowance, or the way on would be the motorway.
    if (_navigating && still >= Config.breakAfter) {
      _latestArrival = _latestArrival?.add(still);
      // Nor is the time spent at a stop driving time.
      if (_nearStop(_position!, 500)) {
        _navStart = _navStart?.add(still);
      }
    }
    _still = still;
    final speed = p.speed >= 0 ? p.speed * 3.6 : null;
    // The course is noise at walking pace: keep none rather than a wrong one.
    _heading = (speed ?? 0) >= 10 && p.heading >= 0 ? p.heading : null;
    if (speed != _speedKmh) setState(() => _speedKmh = speed);
    if (first && !_navigating) {
      _map?.moveCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(target: LatLng(p.latitude, p.longitude), zoom: _homeZoom, tilt: _homeTilt),
        ),
      );
    }
    if (first) _checkInterrupted();
    if (_navigating) {
      if (p.accuracy <= Config.roughFixMeters) _trail.add(_position!);
      _updateGuidance();
      if (_navigating) _updateDriveCamera();
    }
  }

  // ---------------------------------------------------------------- Map

  Future<void> _onStyleLoaded() async {
    final map = _map;
    if (map == null) return;
    _styleReady = true;
    if (_navigating) _updateDriveCamera(again: true); // map rebuilt during a trip
    if (Demo.enabled) {
      // No traffic tiles in the preview (no key, no network): the Bordeaux
      // streets shipped with the page instead.
      await _addDemoStreets(map);
      await _optional(() => MapOverlays.addDangerZones(map));
      await _optional(() async {
        await MapOverlays.addDemoTraffic(map, DemoRoads.loaded?.incidentsGeoJson() ?? const {'type': 'FeatureCollection', 'features': []});
        await MapOverlays.setTrafficVisible(map, _trafficLayer, demo: true);
      });
      await _addRouteLayers(map);
      _loadDangerLines(map);
      return;
    }
    await _optional(() => MapOverlays.addDangerZones(map));
    if (Config.tomtomKey.isNotEmpty) {
      await _optional(() async {
        await MapOverlays.addTraffic(map, night: _night);
        await MapOverlays.setTrafficVisible(map, _trafficLayer);
      });
    }

    await _addRouteLayers(map);
    _loadDangerLines(map);
    _checkTraffic();
  }

  /// Draws something the map can do without: its failure must not stop the
  /// route line from being drawn.
  Future<void> _optional(Future<void> Function() draw) async {
    try {
      await draw();
    } catch (e) {
      debugPrint('Map overlay: ${redactKey('$e')}');
    }
  }

  /// Danger zones without a trip.
  Future<void> _loadDangerLines(MapLibreMapController map) async {
    final zones = await DangerLines.load();
    // The map may have been rebuilt meanwhile (day/night switch).
    if (!mounted || !identical(map, _map) || !_styleReady) return;
    await _optional(() => MapOverlays.setDangerZones(map, zones));
  }

  /// Hidden once a route is shown: it has its own zones, and two different
  /// zones for one camera would narrow down where it is.
  bool get _dangerLinesVisible => _dangerLayer && _plan == null;

  /// Says so when TomTom refuses the map's traffic, instead of an empty map.
  Future<void> _checkTraffic() async {
    if (Demo.enabled || !_trafficLayer || Config.tomtomKey.isEmpty) return;
    try {
      final code = await _jams.tileRefusal(_position ?? Config.defaultPosition);
      if (mounted) setState(() => _trafficRefusal = code);
    } catch (_) {
      // no connection: nothing to report about TomTom
    }
  }

  Future<void> _addDemoStreets(MapLibreMapController map) async {
    final streets = await DemoRoads.load();
    final city = await DemoRoads.loadCity();
    if (streets == null || !mounted) return;
    final look = MapStyle(_night);
    await map.addGeoJsonSource('demo-parks', city.parks);
    await map.addFillLayer('demo-parks', 'demo-parks-layer', FillLayerProperties(fillColor: look.park));
    await map.addGeoJsonSource('demo-water', streets.waterGeoJson());
    await map.addFillLayer('demo-water', 'demo-water-layer', FillLayerProperties(fillColor: look.water));
    await map.addGeoJsonSource('demo-roads', streets.roadsGeoJson());
    // Small streets first, big roads on top; width grows with the zoom.
    Object width(double z10, double z13, double z16) => [
          'interpolate', ['exponential', 1.5], ['zoom'], 10, z10, 13, z13, 16, z16,
        ];
    for (final casing in [true, false]) {
      final extra = casing ? 2.0 : 0.0;
      for (final (id, classes, color, z10, z13, z16) in [
        ('demo-minor', [5], look.road, 0.2, 1.2, 7.5),
        ('demo-street', [4], look.road, 0.4, 2.4, 11.0),
        ('demo-major', [2, 3], look.mainRoad, 1.2, 3.6, 14.0),
        ('demo-motorway', [0, 1], look.motorway, 2.4, 5.0, 15.0),
      ]) {
        await map.addLineLayer(
          'demo-roads',
          casing ? '$id-casing' : id,
          LineLayerProperties(
            lineColor: !casing
                ? color
                : id == 'demo-motorway'
                    ? look.motorwayCasing
                    : look.casing,
            lineWidth: width(z10 + extra / 2, z13 + extra, z16 + extra),
            lineCap: 'round',
            lineJoin: 'round',
          ),
          filter: ['in', ['get', 'c'], ['literal', classes]],
        );
      }
    }
    await map.addGeoJsonSource('demo-buildings', city.buildings);
    await map.addFillExtrusionLayer(
      'demo-buildings',
      'demo-buildings-layer',
      FillExtrusionLayerProperties(
        fillExtrusionColor: look.buildingColor(['get', 'h']),
        fillExtrusionHeight: ['*', MapStyle.heightScale, ['get', 'h']],
      ),
      minzoom: 14,
    );
  }

  Future<void> _addRouteLayers(MapLibreMapController map) async {
    final look = MapStyle(_night);
    await map.addGeoJsonSource('route-alt', _lineGeoJson(null));
    await map.addLineLayer(
      'route-alt',
      'route-alt-layer',
      LineLayerProperties(
        lineColor: MapStyle(_night).otherRoute,
        lineWidth: 5.5,
        lineCap: 'round',
        lineJoin: 'round',
      ),
    );
    // Jams and danger zones of the route: wide bands under the blue line,
    // which always stays visible. Where both overlap, purple dashes over the
    // red band make stripes (elsewhere they are purple on purple).
    await map.addGeoJsonSource('route-danger', _linesOf(const []));
    await map.addGeoJsonSource('route-traffic', _linesOf(const []));
    for (final (source, layer, color, dashes) in [
      ('route-danger', 'route-danger-layer', MapOverlays.dangerColor, null),
      ('route-traffic', 'route-traffic-layer', '#E53935', null),
      ('route-danger', 'route-danger-stripes', MapOverlays.dangerColor, MapOverlays.stripes),
    ]) {
      await map.addLineLayer(
        source,
        layer,
        LineLayerProperties(
          lineColor: color,
          lineWidth: 22,
          lineCap: dashes == null ? 'round' : 'butt',
          lineJoin: 'round',
          lineDasharray: dashes,
        ),
      );
    }
    // The route itself: 'route' right in front of the car, 'route-far' beyond
    // (see [RouteLineCut]). Both casings go under both lines, so the joint
    // does not show.
    await map.addGeoJsonSource('route', _lineGeoJson(null));
    await map.addGeoJsonSource('route-far', _lineGeoJson(null));
    for (final (suffix, color, width) in [('casing', look.routeCasing, 11.0), ('layer', look.route, 7.5)]) {
      for (final source in ['route-far', 'route']) {
        await map.addLineLayer(
          source,
          '$source-$suffix',
          LineLayerProperties(lineColor: color, lineWidth: width, lineCap: 'round', lineJoin: 'round'),
        );
      }
    }
    await map.addGeoJsonSource('route-stops', _pointsOf(const []));
    await map.addCircleLayer(
      'route-stops',
      'route-stops-layer',
      const CircleLayerProperties(
        circleRadius: 8,
        circleColor: '#FFFFFF',
        circleStrokeColor: '#FF9100',
        circleStrokeWidth: 5,
      ),
    );
    if (Demo.enabled) {
      await map.addGeoJsonSource('demo-car', {'type': 'FeatureCollection', 'features': []});
      await map.addImage('demo-car', await carImage(night: _night), false, 3);
      await map.addSymbolLayer(
        'demo-car',
        'demo-car-layer',
        const SymbolLayerProperties(
          iconImage: 'demo-car',
          iconAllowOverlap: true,
          iconIgnorePlacement: true,
          iconRotate: ['get', 'heading'],
          iconRotationAlignment: 'map',
          iconPitchAlignment: 'viewport',
        ),
      );
      await _drawDemoCar();
    }
    await _drawRoute();
    // Map rebuilt (day/night switch, new key) before departure: the whole trip
    // again. Not sooner: a map that has no size yet cannot frame anything.
    final shown = _plan;
    if (shown != null && !_navigating && mounted && identical(map, _map)) {
      await _optional(() => _fitRoute(shown.chosen));
    }
  }

  /// The jammed parts of [r] (TomTom traffic sections with a delay), in
  /// meters along the route.
  static List<(double, double)> _jamStretches(RouteResult r) => [
        for (final t in r.traffic)
          if (t.endMeters case final end? when end > t.startMeters && t.delaySeconds >= 30) (t.startMeters, end),
      ];

  Map<String, dynamic> _pointsOf(List<LatLon> points) => {
    'type': 'FeatureCollection',
    'features': [
      for (final p in points)
        {
          'type': 'Feature',
          'properties': <String, dynamic>{},
          'geometry': {'type': 'Point', 'coordinates': [p.lon, p.lat]},
        },
    ],
  };

  Map<String, dynamic> _linesOf(List<List<LatLon>> lines) => {
    'type': 'FeatureCollection',
    'features': [
      for (final l in lines)
        if (l.length >= 2)
        {
          'type': 'Feature',
          'properties': <String, dynamic>{},
          'geometry': {
            'type': 'LineString',
            'coordinates': [
              for (final p in l) [p.lon, p.lat],
            ],
          },
        },
    ],
  };

  Map<String, dynamic> _linesGeoJson(List<RouteResult> routes) => {
    'type': 'FeatureCollection',
    'features': [
      for (final r in routes) ...(_lineGeoJson(r)['features'] as List),
    ],
  };

  Map<String, dynamic> _lineGeoJson(RouteResult? r) => {
    'type': 'FeatureCollection',
    'features': [
      if (r != null)
        {
          'type': 'Feature',
          'properties': <String, dynamic>{},
          'geometry': {
            'type': 'LineString',
            'coordinates': [
              for (final p in r.points) [p.lon, p.lat],
            ],
          },
        },
    ],
  };

  /// Redraws the whole route (new route, zones, or map style).
  Future<void> _drawRoute() {
    _redrawAll = true;
    return _drawLines();
  }

  /// Sends the lines to the map, one update at a time: a slow one must not
  /// finish after a newer one and bring back the road already driven.
  Future<void> _drawLines() async {
    _linesDirty = true;
    if (_drawingLines) return;
    _drawingLines = true;
    try {
      while (_linesDirty && mounted) {
        _linesDirty = false;
        final map = _map;
        if (map == null || !_styleReady) return;
        final all = _redrawAll;
        _redrawAll = false;
        try {
          await _sendLines(map, all: all);
        } catch (e) {
          // The map was rebuilt meanwhile (day/night): its new style redraws all.
          debugPrint('Route line: $e');
          if (all) _redrawAll = true;
        }
      }
    } finally {
      _drawingLines = false;
    }
  }

  Future<void> _sendLines(MapLibreMapController map, {required bool all}) async {
    final plan = _plan;
    final r = plan?.chosen;
    if (all) {
      // Before departure, the other choices are drawn in grey under the route.
      final others = plan == null || _navigating
          ? const <RouteResult>[]
          : plan.options.where((o) => !identical(o, r)).toList();
      await _optional(() => MapOverlays.setDangerVisible(map, _dangerLinesVisible));
      await map.setGeoJsonSource('route-alt', _linesGeoJson(others));
      await map.setGeoJsonSource(
          'route-stops', _pointsOf([if (r != null) for (final s in _stops) s.position]));
    }
    if (r == null || r.points.length < 2) {
      if (!all) return;
      for (final id in ['route', 'route-far', 'route-traffic', 'route-danger']) {
        await map.setGeoJsonSource(id, _linesOf(const []));
      }
      return;
    }
    final before = all ? null : _drawnCut;
    var from = 0.0;
    if (_navigating && identical(r, _guidedRoute)) {
      from = _drivenMeters;
    } else if (_navigating && _position != null) {
      // Route just received: the car has moved on since it was asked for.
      final g = GuidanceState.compute(_position!, r, lastAlong: 0, until: _nextStopMeters(r));
      if (g.distanceToRoute <= Config.offRouteMeters) from = g.alongMeters;
    }
    if (before != null && before.from == from) return;
    final cut = RouteLineCut.at(from, before);
    // The near part first: it overlaps the old far part for a moment, so the
    // line never shows a hole.
    await map.setGeoJsonSource('route', _linesOf([cut.near(r.points, r.cumulated)]));
    if (before == null || before.split != cut.split) {
      await map.setGeoJsonSource('route-far', _linesOf([cut.far(r.points, r.cumulated)]));
    }
    for (final (id, stretches) in [
      ('route-traffic', _jamStretches(r)),
      ('route-danger', [for (final z in _zones) (z.startMeters, z.endMeters)]),
    ]) {
      final ahead = stretchesAhead(stretches, from);
      if (before != null && listEquals(ahead, stretchesAhead(stretches, before.from))) continue;
      await map.setGeoJsonSource(
          id,
          // Drawn from the far end: dashes start there, so the stripes do not
          // slide as the car eats the near end.
          _linesOf([for (final (start, end) in ahead) sliceLine(r.points, r.cumulated, start, end).reversed.toList()]));
    }
    _drawnCut = cut;
  }

  Future<void> _fitRoute(RouteResult r) async {
    final height = MediaQuery.of(context).size.height;
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final p in r.points) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    // The whole trip is easier to compare on a flat map, north up.
    // Set first and at once: the bounds are framed for the current angle.
    await _map?.moveCamera(CameraUpdate.tiltTo(0));
    await _map?.moveCamera(CameraUpdate.bearingTo(0));
    await _map?.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLon),
          northeast: LatLng(maxLat, maxLon),
        ),
        left: 40,
        right: 40,
        // Phone on its side: 460 points of margins would not fit.
        // The card covers up to 430 points at the bottom.
        top: math.min(140, height * 0.17),
        bottom: math.min(430, height * 0.51),
      ),
    );
  }

  // ---------------------------------------------------------------- Search

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    if (q.trim().length < 3) {
      setState(() {
        _results = [];
        _searchMessage = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 450), () => _runSearch(q));
  }

  /// "Rechercher" on the keyboard: search now, without waiting.
  void _onSearchSubmitted(String q) {
    _debounce?.cancel();
    if (q.trim().length < 3) {
      setState(() => _searchMessage = tr('Tape au moins 3 lettres.', 'Type at least 3 letters.'));
      return;
    }
    _runSearch(q);
  }

  Future<void> _runSearch(String q) async {
    setState(() => _searching = true);
    try {
      final res = await _geocoding.search(q, near: _position);
      if (!mounted || _searchCtrl.text != q) return;
      setState(() {
        _results = res;
        _searchMessage = res.isEmpty ? tr('Aucun résultat pour « $q ».', 'No results for "$q".') : null;
      });
    } catch (e) {
      if (mounted && _searchCtrl.text == q) {
        // Give the providers' errors: "no connection" hid the real cause.
        setState(() => _searchMessage = tr(
              'Recherche impossible (pas de connexion ?)\n${safeError(e)}',
              'Search failed (no connection?)\n${safeError(e)}',
            ));
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _selectDestination(Place place) async {
    if (_navigating) return _previewNext(place);
    if (_addingStop) return _addStop(place);
    FocusScope.of(context).unfocus();
    if (_interrupted != null) _forgetInterrupted();
    setState(() {
      _tollSaverOn = false;
      _tollDismissed = false;
      _tollPlan = null;
      _tollAlerted.clear();
      _destination = place;
      _stops = const [];
      _avoids = _defaultAvoids();
      _plans = const {};
      _results = [];
      _searchMessage = null;
      _searchCtrl.text = place.name;
    });
    await _computeRoute(fit: true);
  }

  // ---------------------------------------------------------------- Stops

  /// Adds [place] after the other stops, before the destination.
  Future<void> _addStop(Place place) async {
    _closePlaceSearch();
    if (_stops.length < maxStops) await _setStops([..._stops, place]);
  }

  /// Before departure: new list of stops, new routes.
  Future<void> _setStops(List<Place> stops) {
    setState(() {
      _stops = stops;
      _tollSaverOn = false;
    });
    return _computeRoute(fit: true);
  }

  /// Where the next stop is on [r], or infinity.
  double _nextStopMeters(RouteResult r) => r.nextStopMeters(_stops.length) ?? double.infinity;

  /// Whether [car] is within [meters] of the last stop reached or the next one.
  bool _nearStop(LatLon car, double meters) =>
      [?_lastStopAt, ?_stops.firstOrNull?.position].any((s) => distanceMeters(s, car) < meters);

  void _checkStop(LatLon car, RouteResult route, GuidanceState g) {
    final at = route.nextStopMeters(_stops.length);
    if (at == null ||
        !stopReached(car, route, at, g.alongMeters, speedKmh: _speedKmh, parked: _still >= Config.breakAfter)) {
      return;
    }
    final stop = _stops.first;
    setState(() => _stops = _stops.sublist(1));
    _lastStopAt = car;
    _beep();
    _showAlert(tr('Étape atteinte : ${stop.name}', 'Stop reached: ${stop.name}'), const Duration(seconds: 10));
    _keepTrip();
    _drawRoute();
  }

  /// While driving: the next stop is given up, straight on to what follows.
  void _skipStop() {
    if (_stops.isEmpty) return;
    setState(() => _stops = _stops.sublist(1));
    _stopRemoved = true;
    _dropProposal();
    _keepTrip();
    _reroute(force: true);
  }

  /// While driving: goes by the place just searched, then on with the trip.
  Future<void> _addNextAsStop() async {
    final place = _nextDestination, to = _destination;
    if (place == null || to == null || _stops.length >= maxStops) return;
    setState(() {
      _nextPlan = null;
      _nextError = null;
    });
    try {
      RoutePlan plan;
      List<Place> before;
      RouteMode mode;
      do {
        before = _stops;
        mode = _mode;
        plan = await _nextRouting.planTrip(
          _position!,
          [place, ...before],
          to.position,
          mode: mode,
          maxDetourPercent: _detourPercent,
          avoid: _avoid,
          heading: _heading,
          tollAware: _tollAware,
        );
        if (!mounted || !_navigating || !identical(_nextDestination, place) || _destination != to) return;
      } while (!identical(before, _stops) || mode != _mode); // a stop reached meanwhile
      _dropNext();
      _dropProposal();
      setState(() => _stops = [place, ...before]);
      _replanAll = _stopRemoved = false; // all planned just now
      _latestArrival = _chillDeadline(plan);
      _forecastAgain(plan);
      await _applyPlan(plan);
      await _computeTollPlan(); // a fare across the new stop does not exist
      _keepTrip();
    } catch (e) {
      if (mounted && identical(_nextDestination, place)) setState(() => _nextError = safeError(e));
    }
  }

  /// The trip is not the one planned at departure any more: its forecast is
  /// the time already driven plus the new [plan].
  void _forecastAgain(RoutePlan plan) {
    final driven = DateTime.now().difference(_navStart ?? DateTime.now()).inSeconds;
    _plannedSeconds = driven + plan.chosen.travelTimeSeconds;
    _searchedAt = DateTime.now();
    _searchedDelay = plan.chosen.trafficDelaySeconds;
  }

  // ------------------------------------------- Search with a route on screen

  /// The search field is open over a trip, or to pick a stop.
  bool get _placeSearch => _tripSearch || _addingStop;

  void _openPlaceSearch() {
    setState(() {
      _navigating ? _tripSearch = true : _addingStop = true;
      _results = [];
      _searchMessage = null;
      _searchCtrl.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _searchFocus.requestFocus());
  }

  void _closePlaceSearch() {
    _debounce?.cancel();
    _searchFocus.unfocus();
    setState(() {
      _tripSearch = _addingStop = false;
      _results = [];
      _searchMessage = null;
      _searchCtrl.text = _destination?.name ?? '';
    });
  }

  /// Computes the way to [place] and offers it. Same mode and ticks (no
  /// tolls...) as the trip under way.
  Future<void> _previewNext(Place place) async {
    _closePlaceSearch();
    setState(() {
      _nextDestination = place;
      _nextPlan = null;
      _nextError = null;
    });
    final from = _position;
    try {
      if (from == null) throw RoutingException(tr('Position GPS pas encore disponible.', 'GPS position not available yet.'));
      final plan = await _nextRouting.plan(
        from,
        place.position,
        mode: _mode,
        maxDetourPercent: _detourPercent,
        avoid: _avoid,
        heading: _heading,
        tollAware: _tollAware,
      );
      if (mounted && identical(_nextDestination, place)) setState(() => _nextPlan = plan);
    } catch (e) {
      if (mounted && identical(_nextDestination, place)) setState(() => _nextError = safeError(e));
    }
  }

  void _dropNext() => setState(() {
        _nextDestination = null;
        _nextPlan = null;
        _nextError = null;
      });

  /// Leaves for the new destination: a new trip starts from here.
  Future<void> _acceptNext() async {
    final place = _nextDestination, plan = _nextPlan;
    if (place == null || plan == null) return;
    _dropNext();
    _proposalTimer?.cancel();
    setState(() {
      _proposal = null;
      _tollSaverOn = false;
      _tollDismissed = false;
      _destination = place;
      _stops = const [];
      _searchCtrl.text = place.name;
      _beginTrip(plan);
    });
    _keepTrip();
    await _applyPlan(plan);
    _computeTollPlan();
  }

  Widget _buildNext(Place place) {
    final r = _nextPlan?.chosen;
    return _sheet(Column(mainAxisSize: MainAxisSize.min, children: [
      Row(
        children: [
          if (r == null && _nextError == null)
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          else
            Icon(r == null ? Icons.error_outline : Icons.place),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(place.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  _nextError ??
                      (r == null
                          ? tr('Calcul du trajet…', 'Calculating route…')
                          : '${formatDuration(r.travelTimeSeconds)} · ${formatDistance(r.lengthMeters)}'
                              '${r.hasToll ? ' · ${tr('péage', 'toll')} ${_tollText(r)}'.trimRight() : ''}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(onPressed: _dropNext, child: Text(tr('Annuler', 'Cancel'))),
          if (r != null) ...[
            if (_stops.length < maxStops) ...[
              const SizedBox(width: 8),
              FilledButton.tonal(onPressed: _addNextAsStop, child: Text(tr('Étape', 'Add stop'))),
            ],
            const SizedBox(width: 8),
            FilledButton(onPressed: _acceptNext, child: Text(tr('Y aller', 'Go'))),
          ],
        ],
      ),
    ]));
  }

  Future<void> _computeRoute({bool fit = false}) async {
    final from = _position;
    final to = _destination;
    if (to == null) return;
    if (from == null) {
      setState(() => _error = tr('Position GPS pas encore disponible.', 'GPS position not available yet.'));
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final request = ++_routeRequest;
    _firstShown = false;
    RoutePlan? first;
    try {
      final RoutePlan plan;
      if (_navigating) {
        plan = await _routing.planTrip(
          from,
          _stops,
          to.position,
          mode: _mode,
          maxDetourPercent: _detourPercent,
          avoid: _avoid,
          heading: _heading,
          tollAware: _tollAware,
        );
      } else {
        // Before departure: 3 routes in each mode.
        final mode = _mode;
        final plans = await _routing.planAll(
          from,
          to.position,
          mode: mode,
          maxDetourPercent: _detourPercent,
          avoidFor: (m) => _avoids[m] ?? const RouteAvoid(),
          tollAware: _tollAware,
          stops: _stops,
          onFirst: (p) {
            if (!mounted || request != _routeRequest || _destination != to) return;
            first = p;
            _firstShown = true;
            _applyPlan(p, fit: fit);
          },
        );
        if (!mounted || request != _routeRequest || _destination != to) return;
        _tellQuota();
        final ready = plans[_mode] ?? plans.values.first;
        // Another choice picked while the other mode was computed stays.
        final picked = _plan?.chosen;
        final touched = first != null && picked != null && !identical(picked, first!.chosen);
        plan = touched ? ready.choose(picked) : ready;
        _plans = {...plans, if (plans.containsKey(_mode)) _mode: plan};
        if (first != null && identical(plan.chosen, _plan?.chosen)) {
          // Same route: only the other choices are new.
          setState(() => _plan = plan);
          await _drawRoute();
          return;
        }
      }
      // Destination cleared or changed meanwhile: drop this result.
      if (!mounted || request != _routeRequest || _destination != to) return;
      await _applyPlan(plan, fit: fit);
    } catch (e) {
      if (mounted && request == _routeRequest) {
        setState(() {
          _error = safeError(e);
          // The route still shown is the one before the change.
          if (_plan case final shown?) _stops = shown.chosen.stops;
        });
      }
    } finally {
      if (mounted && request == _routeRequest) setState(() => _loading = false);
    }
  }

  /// [keepAlerts]: the new plan is the same road as before (traffic
  /// refresh), so jams and danger zones already announced stay silent.
  Future<void> _applyPlan(RoutePlan plan, {bool fit = false, bool keepAlerts = false}) async {
    final old = _plan?.chosen;
    final next = plan.chosen;
    final along = _guidance?.alongMeters;
    final sameZones = keepAlerts && _zonesReady && old != null;
    // Another road while inside a danger zone: the zone stays as long as the
    // new route follows it, even with the camera already behind the car.
    final carried = !keepAlerts && _navigating && old != null && along != null
        ? carriedZone(_zones, along, old, next)
        : null;
    setState(() {
      _plan = plan;
      if (!keepAlerts) {
        _alertedJams.clear();
        _alertedZones.clear();
      }
      _zones = sameZones
          ? shiftZones(_zones, old.cumulated.last, next.cumulated.last)
          : [?carried];
      _zonesReady = sameZones;
    });
    // Preview: the simulated car takes the new route.
    if (Demo.enabled && _navigating && !keepAlerts) _demoDriver = DemoDriver(next);
    if (carried != null) _markAlerted(_alertedZones, next.cumulated.last - carried.endMeters);
    // Recompute the toll split when the route changes before departure; while
    // driving, keep the original suggestion (exiting makes the app reroute).
    if (!_navigating) _computeTollPlan();
    // Danger zones are computed in the background (camera list may download once).
    if (!sameZones) {
      (Demo.enabled ? Future.value(Demo.zones(next)) : _dangerZones.zonesFor(next)).then((z) {
        if (!mounted || !identical(_plan?.chosen, next)) return;
        final all = DangerZoneService.mergeZones([?carried, ...z]);
        // Still the zone already announced, maybe longer: no second beep.
        if (carried != null) _markAlerted(_alertedZones, next.cumulated.last - all.first.endMeters);
        setState(() {
          _zones = all;
          _zonesReady = true;
        });
        _drawRoute();
      });
    }
    await _drawRoute();
    if (fit) await _fitRoute(plan.chosen);
  }

  void _clearRoute() {
    _routeRequest++; // a calculation still running is ignored
    FocusScope.of(context).unfocus();
    setState(() {
      _destination = null;
      _stops = const [];
      _addingStop = false;
      _plan = null;
      _loading = false;
      _error = null;
      _results = [];
      _searchMessage = null;
      _tollPlan = null;
      _tollSaverOn = false;
      _tollDismissed = false;
      _avoids = _defaultAvoids();
      _plans = const {};
      _searchCtrl.clear();
    });
    _drawRoute();
    if (_position case final p?) {
      _map?.animateCamera(CameraUpdate.newCameraPosition(
        CameraPosition(target: LatLng(p.lat, p.lon), zoom: _homeZoom, tilt: _homeTilt),
      ));
    }
  }

  /// Picks another of the proposed routes (before departure).
  void _chooseRoute(RouteResult r) {
    final plan = _plan;
    if (plan == null || identical(plan.chosen, r)) return;
    final chosen = plan.choose(r);
    if (_plans.containsKey(_mode)) _plans = {..._plans, _mode: chosen};
    _applyPlan(chosen);
  }

  // ---------------------------------------------------------------- Navigation

  void _startNavigation() {
    _routeRequest++; // the other modes are not needed any more
    setState(() {
      _loading = false;
      _plans = const {}; // rerouting while driving makes them stale
      _navigating = true;
      _following = true;
      _beginTrip(_plan);
    });
    _listenPosition(); // keeps the GPS on with the screen locked
    _drawRoute();
    WakelockPlus.enable().catchError((_) {}); // refused on some browsers // keep the screen on while driving
    // Map turns with the direction of travel (course from GPS), heading-up.
    _map?.updateMyLocationTrackingMode(MyLocationTrackingMode.trackingGps);
    _updateDriveCamera(again: true);
    if (Demo.enabled && _plan != null) _demoDriver = DemoDriver(_plan!.chosen);
    final every = _mode == RouteMode.normal
        ? const Duration(minutes: 1)
        : Config.rerouteEvery;
    _rerouteTimer = Timer.periodic(every, (_) => _reroute());
    _keepTrip();
    _keepTripTimer?.cancel();
    _keepTripTimer = Timer.periodic(TripWatch.every, (_) => _keepTrip());
    _updateGuidance();
  }

  /// What a trip remembers from its departure.
  void _beginTrip(RoutePlan? plan) {
    _trail.clear();
    _offRouteCount = 0;
    _navStart = DateTime.now();
    _plannedSeconds = plan?.chosen.travelTimeSeconds ?? 0;
    _searchedAt = DateTime.now();
    _searchedDelay = plan?.chosen.trafficDelaySeconds ?? 0;
    _offersMutedUntil = null;
    _latestArrival = _chillDeadline(plan);
    _quotaTold = false;
    _replanAll = _stopRemoved = false;
    _lastStopAt = null;
    _still = Duration.zero;
  }

  /// Chill's time allowance for the whole trip, so that every reroute does
  /// not grant the slider again. A slower route picked on purpose counts.
  DateTime? _chillDeadline(RoutePlan? plan) {
    if (_mode != RouteMode.chill || plan == null) return null;
    final allowed = math.max(
        chillLimitSeconds(plan.fastest, _detourPercent), jamAwareSeconds(plan.chosen));
    return DateTime.now().add(Duration(seconds: allowed));
  }

  void _stopNavigation() {
    _learnPace();
    _paceRecorder.stop();
    _rerouteTimer?.cancel();
    _keepTripTimer?.cancel();
    _tripStore.clear();
    _tripWatch.stop();
    WakelockPlus.disable().catchError((_) {});
    _map?.updateMyLocationTrackingMode(MyLocationTrackingMode.none);
    if (_tripSearch) _closePlaceSearch();
    _flattenMap();
    setState(() {
      _nextDestination = null;
      _nextPlan = null;
      _nextError = null;
      _navigating = false;
      _guidance = null;
      _guidedRoute = null;
      _alertText = null;
      _zoneText = null;
      _proposal = null;
    });
    _rerouteAgain = false;
    _proposalTimer?.cancel();
    _alertTimer?.cancel();
    _listenPosition(); // no GPS in the background without a trip
    _drawRoute();
  }

  // ------------------------------------------------- Trip cut short

  /// Writes down the trip under way, and that the app is still alive.
  void _keepTrip() {
    final to = _destination, start = _navStart;
    if (!_navigating || to == null || start == null) return;
    _tripStore.save(SavedTrip(
      destination: to,
      stops: _stops,
      mode: _mode,
      avoids: _avoids,
      startedAt: start,
      lastSeen: DateTime.now(),
      plannedSeconds: _plannedSeconds,
      latestArrival: _latestArrival,
      tollPlan: _tollSaverOn ? _tollPlan : null,
      tollAlerted: _tollAlerted,
    ));
    _tripWatch.keepAlive(to.name);
  }

  void _forgetInterrupted() {
    _tripStore.clear();
    setState(() {
      _interrupted = null;
      _resuming = false;
      _resumeError = null;
    });
  }

  /// Called once the position and the saved trip may both be known: drops a
  /// trip that had in fact arrived, or goes on with a "Reprendre" tapped
  /// before the first GPS fix.
  void _checkInterrupted() {
    final trip = _interrupted;
    if (trip == null || _position == null) return;
    if (!trip.worthResuming(DateTime.now(), _position)) {
      _forgetInterrupted();
    } else if (_resuming) {
      _resumeTrip();
    }
  }

  /// Leaves again for the same destination, from here, with the same mode
  /// and options. Departure time and forecast stay those of the whole trip.
  Future<void> _resumeTrip() async {
    final trip = _interrupted;
    if (trip == null) return;
    setState(() {
      _resuming = true;
      _resumeError = null;
    });
    final from = _position;
    if (from == null) return; // _checkInterrupted goes on at the first fix
    // The time spent with the app closed is a break too.
    final latest = trip.latestArrival?.add(DateTime.now().difference(trip.lastSeen));
    final RoutePlan plan;
    try {
      plan = await _routing.planTrip(
        from,
        trip.stops,
        trip.destination.position,
        mode: trip.mode,
        maxDetourPercent: _detourPercent,
        avoid: trip.avoids[trip.mode] ?? const RouteAvoid(),
        heading: _heading,
        arriveWithinSeconds: trip.mode == RouteMode.chill && latest != null
            ? math.max(0, latest.difference(DateTime.now()).inSeconds)
            : null,
        tollAware: _tollAware,
      );
    } catch (e) {
      if (mounted && _resuming && identical(_interrupted, trip)) {
        setState(() {
          _resuming = false;
          _resumeError = safeError(e);
        });
      }
      return;
    }
    // Cancelled, or another destination picked meanwhile.
    if (!mounted || !_resuming || !identical(_interrupted, trip)) return;
    setState(() {
      _interrupted = null;
      _resuming = false;
      _destination = trip.destination;
      _stops = trip.stops;
      _searchCtrl.text = trip.destination.name;
      _mode = trip.mode;
      _avoids = trip.avoids;
      _tollPlan = trip.tollPlan;
      _tollSaverOn = trip.tollPlan != null;
      _tollAlerted.addAll(trip.tollAlerted);
      _plan = plan;
    });
    _startNavigation();
    if (!_navigating) return; // already there
    _navStart = trip.startedAt;
    _plannedSeconds = trip.plannedSeconds;
    _latestArrival = latest ?? _latestArrival;
    _keepTrip();
    _tellQuota();
    await _applyPlan(plan);
  }

  Widget _buildResume(SavedTrip trip) {
    final ago = DateTime.now().difference(trip.lastSeen).inSeconds;
    return _sheet(
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Reprendre le trajet ?', 'Resume the trip?'),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(trip.destination.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (trip.stops.isNotEmpty)
            Text('${tr('par', 'via')} ${trip.stops.map((s) => s.name).join(', ')}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            _resumeError ??
                (!_resuming
                    ? (ago < 60
                        ? tr("Interrompu à l'instant", 'Interrupted just now')
                        : tr('Interrompu il y a ${formatDuration(ago)}', 'Interrupted ${formatDuration(ago)} ago'))
                    : _position == null
                        ? tr('En attente du GPS…', 'Waiting for GPS…')
                        : tr('Calcul du trajet…', 'Calculating route…')),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: _forgetInterrupted, child: Text(tr('Non merci', 'No thanks'))),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _resuming ? null : _resumeTrip,
                icon: _resuming
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.navigation),
                label: Text(tr('Reprendre', 'Resume')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Arrival summary: real trip time against the forecast at departure.
  void _showArrival() {
    final start = _navStart;
    if (start == null || !mounted) return;
    final real = DateTime.now().difference(start).inSeconds;
    final diff = real - _plannedSeconds;
    final diffText = diff.abs() < 60
        ? tr("pile à l'heure", 'right on time')
        : diff > 0
        ? tr('${formatDuration(diff)} de plus que prévu', '${formatDuration(diff)} longer than planned')
        : tr('${formatDuration(-diff)} de moins que prévu', '${formatDuration(-diff)} shorter than planned');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.flag),
        title: Text(tr('Arrivé !', 'Arrived!')),
        content: Text(
          '${tr('Durée réelle', 'Actual time')} : ${formatDuration(real)}\n'
          '${tr('Prévue au départ', 'Planned at departure')} : ${formatDuration(_plannedSeconds)}\n'
          '($diffText)',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Remaining time on the current route.
  int _remainingSeconds() {
    final r = _plan?.chosen;
    final g = _guidance;
    if (r == null) return 0;
    return g == null ? r.travelTimeSeconds : r.secondsLeft(g.alongMeters);
  }

  void _acceptProposal() {
    final p = _proposal;
    _proposalTimer?.cancel();
    setState(() => _proposal = null);
    if (p != null) _applyPlan(p);
  }

  void _dismissProposal() {
    _proposalTimer?.cancel();
    _offersMutedUntil = DateTime.now().add(const Duration(minutes: 10));
    setState(() => _proposal = null);
  }

  /// Recalculation while driving.
  ///
  /// Off route (or mode changed): a new route is applied right away.
  /// Periodic traffic check: the current route first gets its live time
  /// again, same roads. Another route is searched only when a jam has
  /// appeared on ours, or every few minutes, and offered (accept / ignore)
  /// when it is worth it (see [pickOffer]). The road never changes by itself.
  Future<void> _reroute({bool force = false}) async {
    if (!_navigating) return;
    // A new mode or a stop taken out that could not be planned: tried again.
    if (_replanAll || _stopRemoved) force = true;
    if (_rerouting) {
      final now = _reroutingFor;
      if (force && (now == null || !now.force || now.mode != _mode)) _rerouteAgain = true;
      return;
    }
    // Preview: the simulated car follows its route; only a mode change reroutes.
    if (Demo.enabled && !force) return;
    final from = _position, to = _destination;
    if (from == null || to == null) return;
    final stops = _stops;
    _rerouting = true;
    _reroutingFor = (force: force, mode: _mode);
    var applied = false;
    try {
      var current = _plan?.chosen;
      if (!force && current != null) {
        final before = _plan!;
        final live = await _routing.refresh(current, _guidance?.alongMeters ?? 0, stopsLeft: stops.length);
        if (!mounted || !_navigating || _rerouteAgain || !identical(_plan, before)) return;
        if (live == null) return; // no network: keep the route and its times
        current = live;
        await _applyPlan(RoutePlan(live, before.fastest), keepAlerts: true);
        if (!mounted || !_navigating || _rerouteAgain || _destination != to || !_shouldSearch(live)) return;
      }
      final shown = _plan;
      if (!force && current != null) {
        // A small detour around the jams first: same trip, few requests.
        final local = await _routing.localDetour(current, _mode, avoid: _avoid, tollAware: _tollAware);
        if (!mounted || !_navigating || _rerouteAgain || !identical(_plan, shown)) return;
        final offer = local == null ? null : _pickOffer(current, [local]);
        if (offer != null) {
          _searchedAt = DateTime.now();
          _searchedDelay = current.trafficDelaySeconds;
          _offer(RoutePlan(offer, shown!.fastest));
          return;
        }
      }
      final start = _position ?? from;
      // Without a stop, the time it took is not Chill's to spend.
      final latest = _stopRemoved ? null : _latestArrival;
      final plan = await _routing.planTrip(
        start,
        stops,
        to.position,
        mode: _mode,
        maxDetourPercent: _detourPercent,
        avoid: _avoid,
        heading: _heading,
        arriveWithinSeconds: _mode == RouteMode.chill && latest != null
            ? math.max(0, latest.difference(DateTime.now()).inSeconds)
            : null,
        tollAware: _tollAware,
        urgent: force,
        current: current,
        keepNextLegs: force && !_replanAll,
      );
      if (!mounted || !_navigating || _rerouteAgain || _destination != to || !identical(_stops, stops)) return;
      _searchedAt = DateTime.now();
      _tellQuota();
      if (force || current == null) {
        if (_stopRemoved) {
          final saved = _remainingSeconds() - plan.chosen.travelTimeSeconds;
          _latestArrival = _latestArrival?.subtract(Duration(seconds: math.max(0, saved)));
          _forecastAgain(plan);
        }
        final tripChanged = _stopRemoved;
        _replanAll = _stopRemoved = false;
        if (_mode == RouteMode.chill) _latestArrival ??= _chillDeadline(plan);
        _searchedDelay = plan.chosen.trafficDelaySeconds;
        _dropProposal(); // it left from the road before
        applied = true;
        await _applyPlan(plan);
        if (tripChanged) await _computeTollPlan();
        return;
      }
      _searchedDelay = current.trafficDelaySeconds;
      if (!identical(_plan, shown)) return;
      // Normal's other choices may be the small change its first one is not.
      final offer = _pickOffer(current, [plan.chosen, if (_mode == RouteMode.normal) ...plan.alternatives]);
      if (offer != null) _offer(RoutePlan(offer, plan.fastest));
    } catch (_) {
      // keep the current route when offline
    } finally {
      _rerouting = false;
      _reroutingFor = null;
      _offRouteCount = 0;
      // A stop reached or taken out meanwhile: the answer was for the old list.
      if (force &&
          _navigating &&
          _destination == to &&
          !identical(_stops, stops) &&
          (!applied || _stopRemoved)) {
        _rerouteAgain = true;
      }
      if (_rerouteAgain) {
        _rerouteAgain = false;
        if (mounted) unawaited(_reroute(force: true));
      }
    }
  }

  void _dropProposal() {
    _proposalTimer?.cancel();
    if (_proposal != null) setState(() => _proposal = null);
  }

  RouteResult? _pickOffer(RouteResult current, List<RouteResult> candidates) =>
      pickOffer(current, candidates, tripSeconds: _plannedSeconds, tollAware: _tollAware);

  void _offer(RoutePlan plan) {
    _proposalTimer?.cancel();
    setState(() => _proposal = plan);
    _beep();
    _proposalTimer = Timer(const Duration(seconds: 20), () {
      if (mounted) setState(() => _proposal = null);
    });
  }

  /// Searching costs several TomTom requests: only when the jams on our
  /// route got worse by a minute, or [Config.searchEvery] after the last one.
  bool _shouldSearch(RouteResult live) {
    final muted = _offersMutedUntil;
    // An ignored offer is not repeated for a while, unless a big jam appears.
    if (muted != null && DateTime.now().isBefore(muted) && live.trafficDelaySeconds - _searchedDelay < 300) {
      return false;
    }
    final last = _searchedAt;
    return last == null ||
        live.trafficDelaySeconds - _searchedDelay >= 60 ||
        DateTime.now().difference(last) >= Config.searchEvery;
  }

  /// Says once per trip that jams are no longer avoided.
  void _tellQuota() {
    if (!_jams.quotaReached || _quotaTold) return;
    _quotaTold = true;
    _showAlert(
      tr('Quota TomTom atteint : les bouchons ne sont plus évités', 'TomTom quota reached: jams are no longer avoided'),
      const Duration(seconds: 10),
    );
  }

  void _changeModeWhileDriving(RouteMode mode) {
    setState(() => _mode = mode);
    _latestArrival = null; // set again from the new mode's route
    _replanAll = true;
    _settings.setRouteMode(mode.name);
    _keepTrip();
    _rerouteTimer?.cancel();
    final every = _mode == RouteMode.normal
        ? const Duration(minutes: 1)
        : Config.rerouteEvery;
    _rerouteTimer = Timer.periodic(every, (_) => _reroute());
    _dropProposal(); // made for the other mode
    _reroute(force: true);
  }

  Future<void> _runOfflineAuto() async {
    if (Demo.enabled) return; // no downloads in the web preview
    Place? home;
    for (final f in _favorites) {
      if (_isHomeName(f.name)) home = f;
    }
    await _offlineAuto.run(_favorites, home: home);
  }

  void _updateGuidance() {
    final pos = _position;
    final route = _plan?.chosen;
    if (pos == null || route == null) return;
    final last = identical(route, _guidedRoute) ? _guidance : null;
    final g = GuidanceState.compute(pos, route, lastAlong: last?.alongMeters ?? 0, until: _nextStopMeters(route));
    setState(() => _guidance = g);
    if (g.distanceToRoute <= Config.offRouteMeters) {
      // The iPhone's arrow glides from the previous fix to this one: the line
      // starts at the previous one, under the arrow, not ahead of it.
      _drivenMeters = Demo.enabled ? g.alongMeters : math.min(last?.alongMeters ?? g.alongMeters, g.alongMeters);
    } else if (last == null) {
      _drivenMeters = 0;
    }
    _guidedRoute = route;
    _drawLines();
    _recordPace(pos, route, g);
    _checkStop(pos, route, g);

    if (g.remainingMeters < 30) {
      _beep();
      _stopNavigation();
      _showArrival();
      return;
    }
    if (g.distanceToRoute > Config.offRouteMeters) {
      // A very rough position (tunnel, car park) says nothing.
      if (_fixAccuracy <= Config.roughFixMeters && ++_offRouteCount >= 3) _reroute(force: true);
    } else {
      _offRouteCount = 0;
    }
    _checkAlerts(g, route);
    _checkDangerZones(g);
    _checkTollStops();
  }

  void _recordPace(LatLon pos, RouteResult route, GuidanceState g) {
    final time = _fixTime;
    if (Demo.enabled || time == null || !DrivingPace.current.enabled) return;
    // Dropping someone off or looking for a place to park is not driving.
    if (_nearStop(pos, 300)) return _paceRecorder.stop();
    _paceRecorder.add(pos, time, route,
        along: g.alongMeters, distanceToRoute: g.distanceToRoute, speedKmh: _speedKmh);
    // Saved along the way: iOS may close the app before the arrival.
    if (_paceRecorder.measuredSeconds >= 900) _learnPace();
  }

  void _learnPace() {
    final measured = _paceRecorder.take();
    if (measured.isEmpty) return;
    DrivingPace.current
      ..learn(measured)
      ..save();
  }

  /// "Learned from 3 h 20 of driving: town +8 %, road -2 %, motorway 0 %".
  String _paceText(DrivingPace pace) {
    if (!pace.enabled) return tr('Temps TomTom, sans correction', 'TomTom times, not corrected');
    if (pace.learnedSeconds < 60) {
      return tr('Rien d\'appris pour l\'instant. Tout reste sur ce téléphone.',
          'Nothing learned yet. Everything stays on this phone.');
    }
    String kind(RoadKind k, String name) {
      final percent = ((pace.factor(k) - 1) * 100).round();
      return '$name ${percent > 0 ? '+' : ''}$percent %';
    }

    final kinds = [
      kind(RoadKind.town, tr('ville', 'town')),
      kind(RoadKind.country, tr('route', 'road')),
      kind(RoadKind.motorway, tr('autoroute', 'motorway')),
    ].join(', ');
    return tr('Temps corrigés d\'après ${formatDuration(pace.learnedSeconds.round())} de conduite\u00A0: $kinds',
        'Times corrected from ${formatDuration(pace.learnedSeconds.round())} of driving: $kinds');
  }

  /// Sound alert when approaching a reported slowdown on the route.
  void _checkAlerts(GuidanceState g, RouteResult route) {
    final total = route.cumulated.isEmpty ? 0.0 : route.cumulated.last;
    for (final t in route.traffic) {
      final ahead = t.startMeters - g.alongMeters;
      if (ahead <= 0 || ahead >= 1500) continue;
      if (!_markAlerted(_alertedJams, total - t.startMeters)) continue;
      _beep();
      final delay = t.delaySeconds > 60
          ? ' (+${formatDuration(t.delaySeconds)})'
          : '';
      _showAlert(
        '${trafficLabel(t.kind)} ${tr('dans', 'in')} ${formatDistance(ahead)}$delay',
        const Duration(seconds: 12),
      );
    }
  }

  /// Legal danger-zone alert: one beep 500 m before the zone, then a
  /// banner until its end ("dans 450 m", then "encore 1,2 km"). The camera
  /// position is never given.
  void _checkDangerZones(GuidanceState g) {
    final route = _plan?.chosen;
    if (route == null || route.cumulated.isEmpty) return;
    final total = route.cumulated.last;
    final z = nextDangerZone(_zones, g.alongMeters);
    String? text;
    if (z != null) {
      if (_markAlerted(_alertedZones, total - z.endMeters)) _beep();
      final ahead = z.startMeters - g.alongMeters;
      text = ahead > 0
          ? '${tr('Zone de danger dans', 'Danger zone in')} ${formatDistance(ahead)}'
          : '${tr('Zone de danger', 'Danger zone')} · ${tr('encore', 'for')} ${formatDistance(z.endMeters - g.alongMeters)}';
    }
    if (text != _zoneText) setState(() => _zoneText = text);
  }

  /// Records an alert at [toDestination] meters from the destination.
  /// Returns false when one was already given within 300 m of it.
  bool _markAlerted(List<double> given, double toDestination) {
    if (given.any((d) => (d - toDestination).abs() < 300)) return false;
    given.add(toDestination);
    return true;
  }

  /// Shows [text] in the red banner for [duration]. A newer alert replaces
  /// the current one and gets its full display time.
  void _showAlert(String text, Duration duration) {
    _alertTimer?.cancel();
    setState(() => _alertText = text);
    _alertTimer = Timer(duration, () {
      if (mounted) setState(() => _alertText = null);
    });
  }

  void _beep() {
    _alertSound.play(onError: () => SystemSound.play(SystemSoundType.alert));
    HapticFeedback.heavyImpact();
  }

  /// Points of the screen hidden by the banner and by the trip card.
  static const _bannerHeight = 100.0, _tripCardHeight = 110.0;

  /// Height of the line about the next stop in the trip card.
  static const _stopLineHeight = 40.0;
  double get _stopLine => _navigating && _stops.isNotEmpty ? _stopLineHeight : 0;

  /// Frames the road ahead of the car: zooms out at speed (motorway) and in
  /// at low speed (town), flat or tilted (setting). [again] sends it even if
  /// nothing changed, after something else moved the map.
  void _updateDriveCamera({bool again = false}) {
    final map = _map, pos = _position;
    if (!_following || map == null || pos == null) return; // or the driver is looking around the map
    final screen = MediaQuery.of(context);
    final view = DriveCamera.view(
      threeD: _threeD,
      kmh: _speedKmh ?? 0,
      size: screen.size,
      top: screen.padding.top + _bannerHeight,
      bottom: screen.padding.bottom + _tripCardHeight + _stopLine,
      latitude: pos.lat,
    );
    if (again || view != _driveView) {
      if (again || view.topInset != _driveView?.topInset) {
        map.updateContentInsets(EdgeInsets.only(top: view.topInset));
      }
      _driveView = view;
      _cameraTries = 4;
    }
    if (Demo.enabled || _cameraTries == 0) return; // the preview moves its own camera
    final now = map.cameraPosition;
    if (!again && now != null && (now.zoom - view.zoom).abs() < 0.1 && (now.tilt - view.tilt).abs() < 1) {
      _cameraTries = 0; // reached: a pinch by the driver is kept from now on
      return;
    }
    _cameraTries--;
    map.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(
        target: LatLng(pos.lat, pos.lon),
        zoom: view.zoom,
        tilt: view.tilt,
        bearing: _heading ?? _bearing,
      )),
      duration: const Duration(milliseconds: 800),
    );
  }

  /// Without a trip: close enough to see the streets around, tilted to show
  /// the buildings unless the flat view was chosen.
  static const _homeZoom = 15.0;
  double get _homeTilt => _threeD ? 45 : 0;

  /// End of the trip: back to a flat map, centred on the whole screen.
  Future<void> _flattenMap() async {
    _driveView = null;
    _cameraTries = 0;
    await _map?.updateContentInsets(EdgeInsets.zero);
    await _map?.animateCamera(CameraUpdate.tiltTo(0));
  }

  String _modeName(RouteMode m) => switch (m) {
        RouteMode.normal => 'Normal',
        RouteMode.chill => tr('Balade', 'Scenic'),
      };

  /// Shown once the driver has moved the map while navigating: follows the
  /// car again, heading-up, with the speed-based zoom.
  /// Map bearing in degrees (0 = north up), for the compass.
  double _bearing = 0;

  /// Compass under the search bar / guidance banner: the needle shows north;
  /// a tap turns the map back to north up (before departure).
  Widget _buildCompass() {
    final top = MediaQuery.of(context).padding.top + (_navigating ? 116 : _destination == null ? 124 : 80);
    return Positioned(
      top: top,
      right: 12,
      child: Material(
        shape: const CircleBorder(),
        elevation: 4,
        color: Look.theme(night: _night).colorScheme.surface,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _navigating
              ? null
              : () => _map?.animateCamera(CameraUpdate.bearingTo(0)),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Transform.rotate(
              angle: -_bearing * math.pi / 180,
              child: CustomPaint(painter: _CompassPainter(night: _night)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecenterButton() {
    return Positioned(
      right: 16,
      bottom: MediaQuery.of(context).padding.bottom + (_plan != null ? 130 : 24) + 72 + _stopLine,
      child: FloatingActionButton.extended(
        heroTag: 'recenter',
        backgroundColor: Look.orange,
        foregroundColor: Look.onOrange,
        shape: const StadiumBorder(),
        onPressed: _recenter,
        icon: const Icon(Icons.navigation),
        label: Text(tr('Recentrer', 'Re-centre')),
      ),
    );
  }

  /// Small buttons above the trip card: settings and search, without leaving
  /// the trip. Side by side: the re-centre button is just above, and a phone
  /// on its side has no height to spare.
  Widget _buildTripButtons() {
    return Positioned(
      right: 16,
      bottom: MediaQuery.of(context).padding.bottom + 130 + _stopLine,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.small(
            heroTag: 'trip-settings',
            tooltip: tr('Réglages', 'Settings'),
            onPressed: _openSettings,
            child: const Icon(Icons.tune),
          ),
          const SizedBox(width: 8),
          FloatingActionButton.small(
            heroTag: 'trip-search',
            tooltip: tr('Rechercher', 'Search'),
            onPressed: _openPlaceSearch,
            child: const Icon(Icons.search),
          ),
        ],
      ),
    );
  }

  /// Rates the road just driven: above the speed, or beside it when the phone
  /// is on its side.
  Widget _buildRoadMarkButton() {
    final screen = MediaQuery.of(context);
    final wide = screen.size.width > screen.size.height;
    return Positioned(
      left: screen.padding.left + (wide ? 160 : 16),
      bottom: screen.padding.bottom + (wide ? 130 : 212) + _stopLine,
      child: RoadMarkButton(store: _roadMarks, stretch: () => _trail.stretch),
    );
  }

  Future<({String? road, String? town})> _locateMark(RoadMark mark) async => (
        road: mark.roadName ?? await _engine?.roadName(mark.road),
        town: mark.town ?? await _geocoding.townAt(mark.road[mark.road.length ~/ 2]),
      );

  void _recenter() {
    setState(() => _following = true);
    _map?.updateMyLocationTrackingMode(MyLocationTrackingMode.trackingGps);
    _updateDriveCamera(again: true);
  }

  // ---------------------------------------------------------------- Favourites

  Future<void> _addFavorite(Place place) async {
    final ctrl = TextEditingController(text: place.name);
    final typed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Ajouter aux favoris', 'Add to favourites')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(hintText: tr('Maison, Boulot…', 'Home, Work…')),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: ActionChip(
                avatar: const Icon(Icons.home, size: 18),
                label: Text(_homeLabel),
                onPressed: () => Navigator.pop(ctx, _homeName),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Annuler', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(tr('Enregistrer', 'Save')),
          ),
        ],
      ),
    );
    if (typed == null || typed.isEmpty) return;
    // "Home" typed in English is the same favourite as "Maison".
    final name = _isHomeName(typed) ? _homeName : typed;
    // Only one "Maison": a new one replaces the old one.
    final others = name == _homeName
        ? _favorites.where((f) => !_isHomeName(f.name))
        : _favorites;
    setState(
      () =>
          _favorites = [...others, Place(name, place.subtitle, place.position)],
    );
    await _favoritesStore.save(_favorites);
    _runOfflineAuto();
  }

  Future<void> _removeFavorite(Place fav) async {
    setState(() => _favorites = _favorites.where((f) => f != fav).toList());
    await _favoritesStore.save(_favorites);
    _runOfflineAuto(); // deletes its offline map
  }

  /// Stored name of the home favourite (shown as "Home" in English).
  static const _homeName = 'Maison';

  String get _homeLabel => tr(_homeName, 'Home');

  static bool _isHomeName(String name) {
    final n = name.trim().toLowerCase();
    return n == 'maison' || n == 'home';
  }

  Place? get _home {
    for (final f in _favorites) {
      if (_isHomeName(f.name)) return f;
    }
    return null;
  }

  void _onHomeTap() {
    final home = _home;
    if (home != null) {
      _selectDestination(home);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr('Cherche ton adresse (ou appui long sur la carte), puis touche ☆ et choisis « Maison ».',
              'Search for your address (or long-press the map), then tap ☆ and choose "Home".'),
        ),
        duration: const Duration(seconds: 6),
      ),
    );
  }

  // ---------------------------------------------------------------- Péage malin

  /// Computes the toll split for the current route (before departure).
  Future<void> _computeTollPlan() async {
    final route = _plan?.chosen;
    setState(() {
      _tollPlan = null;
      _tollAlerted.clear();
    });
    if (route == null || !route.hasToll) return;
    final plan = await _tollSaver.planFor(route);
    if (!mounted || !identical(_plan?.chosen, route)) return;
    setState(() => _tollPlan = plan);
  }

  /// Announces each suggested exit when it is about 1.5 km away.
  void _checkTollStops() {
    final plan = _tollPlan, pos = _position;
    if (!_tollSaverOn || plan == null || pos == null) return;
    final route = _plan?.chosen;
    final g = _guidance;
    for (final s in plan.stops) {
      if (_tollAlerted.contains(s.index)) continue;
      // Skip exits already behind us on the current route.
      if (route != null && g != null &&
          projectOnPolyline(s.position, route.points, cumulated: route.cumulated).alongMeters < g.alongMeters) {
        continue;
      }
      if (distanceMeters(pos, s.position) < 1500) {
        _tollAlerted.add(s.index);
        _beep();
        _showAlert(
          tr('Péage malin : sors à ${s.name}, paie et reprends un ticket',
              'Toll saver: exit at ${s.name}, pay and take a new ticket'),
          const Duration(seconds: 20),
        );
      }
    }
  }

  String _euros(double v) => L10n.en
      ? '€${v.toStringAsFixed(2)}'
      : '${v.toStringAsFixed(2).replaceAll('.', ',')} €';

  /// Toll price of [r], "≈" when a part of it is estimated, empty if unknown.
  String _tollText(RouteResult r) {
    final toll = r.toll;
    if (toll == null || toll.euros <= 0) return '';
    return '${toll.estimated ? '≈ ' : ''}${_euros(toll.euros)}';
  }

  /// Suggestion card: "Économiser 3,40 € (+12 min)" with accept / ignore.
  Widget? _buildTollSaver() {
    final plan = _tollPlan;
    if (plan == null) return null;
    if (_tollDismissed && !_tollSaverOn) {
      // No more prompting this trip, just a discreet way to turn it on.
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => _tollSaverOn = true),
          icon: const Icon(Icons.savings_outlined, size: 18),
          label: Text('${tr('Péage malin', 'Toll saver')} (${_euros(plan.saving)})'),
        ),
      );
    }
    final names = plan.stops.map((s) => s.name).join(', ');
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Look.orange.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(Look.blockRadius),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.savings_outlined),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _tollSaverOn
                  ? tr('Péage malin activé : ${_euros(plan.saving)} économisés',
                      'Toll saver on: ${_euros(plan.saving)} saved')
                  : '${tr('Économiser', 'Save')} ${_euros(plan.saving)} (+${formatDuration(plan.extraSeconds)})',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        Text(tr('${_euros(plan.splitPrice)} au lieu de ${_euros(plan.fullPrice)}. '
                'Sors, paie et reprends un ticket à : $names.',
            '${_euros(plan.splitPrice)} instead of ${_euros(plan.fullPrice)}. '
                'Exit, pay and take a new ticket at: $names.')),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          if (_tollSaverOn)
            TextButton(onPressed: () => setState(() => _tollSaverOn = false), child: Text(tr('Annuler', 'Cancel')))
          else ...[
            TextButton(onPressed: () => setState(() => _tollDismissed = true), child: Text(tr('Non merci', 'No thanks'))),
            FilledButton.tonal(onPressed: () => setState(() => _tollSaverOn = true), child: Text(tr('Activer', 'Turn on'))),
          ],
        ]),
      ]),
    );
  }

  // ---------------------------------------------------------------- Offline map

  /// Downloads the map around the route for areas
  /// without mobile data. Routing and traffic still need a connection.
  Future<void> _downloadOffline(RouteResult r) async {
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final p in r.points) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    const pad = 0.05; // about 5 km
    final bounds = LatLngBounds(
      southwest: LatLng(minLat - pad, minLon - pad),
      northeast: LatLng(maxLat + pad, maxLon + pad),
    );
    try {
      await OfflineMaps().download(
        OfflineRegionDefinition(
          bounds: bounds,
          mapStyleUrl: Config.offlineStyle,
          minZoom: 5,
          maxZoom: 14,
        ),
        name: _destination?.name ?? tr('Trajet', 'Trip'),
        onProgress: (percent) {
          if (mounted) _showOfflineStatus('${tr('Carte hors ligne', 'Offline map')} : ${percent.round()} %');
        },
      );
      if (mounted) _showOfflineStatus(_offlineDone);
    } catch (e) {
      if (mounted) _showOfflineStatus('${tr('Téléchargement impossible', 'Download failed')} : ${safeError(e)}');
    }
  }

  Timer? _offlineTimer;

  /// Shows a download status line that hides itself after a few seconds
  /// without news (a stuck "100 %" never stays on screen).
  void _showOfflineStatus(String text) {
    setState(() => _offlineStatus = text);
    _offlineTimer?.cancel();
    _offlineTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _offlineStatus = null);
    });
  }

  String get _offlineDone =>
      tr('Carte du trajet enregistrée hors ligne', 'Trip map saved for offline use');

  // ---------------------------------------------------------------- Settings

  /// The key is typed once and kept on the phone only. The saved key is not
  /// shown again; an empty field changes nothing.
  Future<void> _editTomtomKey() async {
    final typed = await showDialog<String>(context: context, builder: (_) => const TomtomKeyDialog());
    final key = typed?.trim() ?? '';
    if (key.isEmpty || !mounted) return;
    await _settings.setTomtomKey(key);
    if (!mounted) return;
    setState(() {
      Config.tomtomKey = key;
      _trafficRefusal = null;
      _mapRevision++; // the traffic tiles carry the key
    });
  }

  /// The settings that change the routes or their times.
  Object _routeSettings() => (
        _detourPercent,
        _tollAware,
        Config.tomtomKey,
        L10n.lang,
        DrivingPace.current.enabled,
        DrivingPace.current.stats.isEmpty,
      );

  static const _linePadding = EdgeInsets.symmetric(horizontal: 12);

  /// Settings about one subject, on one block under its title.
  Widget _settingsGroup(BuildContext context, String title, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
          child: Text(title,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant)),
        ),
        Material(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(Look.cardRadius - 4),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ),
      ],
    );
  }

  /// Settings changed during a trip. The road never changes by itself: they
  /// count from the next search, made now, and a better route is offered.
  void _applySettingsWhileDriving(int detourBefore) {
    final fastest = _plan?.fastest;
    if (fastest != null && _detourPercent != detourBefore) {
      // Chill's allowance was set at departure: lengthen or shorten it.
      _latestArrival = _latestArrival?.add(Duration(
          seconds: chillLimitSeconds(fastest, _detourPercent) - chillLimitSeconds(fastest, detourBefore)));
      _keepTrip();
    }
    _searchedAt = null;
    _offersMutedUntil = null;
    _dropProposal(); // made with the old settings
    _reroute();
  }

  void _openSettings() {
    final before = _routeSettings();
    final detourBefore = _detourPercent;
    final screen = MediaQuery.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      // During a trip, the next turn stays readable above the settings.
      barrierColor: _navigating ? Colors.transparent : null,
      constraints: BoxConstraints(
        maxHeight: _navigating
            ? screen.size.height - screen.padding.top - _bannerHeight - 12
            : screen.size.height * 0.9,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void update(VoidCallback f) {
            setState(f);
            setSheet(() {});
          }

          Widget choice<T>(String title, List<(T, IconData?, String)> choices, T selected, ValueChanged<T> onChanged) =>
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  PillChoice<T>(
                    height: 44,
                    background: Theme.of(ctx).colorScheme.outlineVariant,
                    choices: choices,
                    selected: selected,
                    onChanged: onChanged,
                  ),
                ]),
              );

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(tr('Réglages', 'Settings'),
                      style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
                ),
                _settingsGroup(ctx, tr('Mode Balade', 'Scenic mode'), [
                  ListTile(
                    contentPadding: _linePadding,
                    leading: const IconTile(Icons.landscape),
                    title: Text(tr('Détour max accepté', 'Max detour accepted')),
                    subtitle: Text(_detourPercent == 0
                        ? tr('Aucun', 'None')
                        : '+$_detourPercent % ${tr('du trajet le plus rapide', 'of the fastest route')}'),
                  ),
                Slider(
                  value: _detourPercent.toDouble(),
                  min: 0,
                  max: 100,
                  divisions: 10,
                  label: '+$_detourPercent %',
                  onChanged: (v) => update(() => _detourPercent = v.round()),
                  onChangeEnd: (v) => _settings.setDetourPercent(v.round()),
                ),
                ]),
                _settingsGroup(ctx, tr('Affichage', 'Display'), [
                  choice<String>(tr('Thème', 'Theme'), [
                    ('auto', Icons.brightness_auto, 'Auto'),
                    ('light', Icons.light_mode, tr('Clair', 'Light')),
                    ('dark', Icons.dark_mode, tr('Sombre', 'Dark')),
                  ], _themeMode, (v) {
                    update(() => _themeMode = v);
                    _settings.setThemeMode(v);
                  }),
                  choice<bool>(tr('Vue de la carte', 'Map view'), const [
                    (false, Icons.map_outlined, '2D'),
                    (true, Icons.view_in_ar, '3D'),
                  ], _threeD, (v) {
                    update(() => _threeD = v);
                    _settings.setMap3d(v);
                    if (_navigating) {
                      _updateDriveCamera();
                    } else if (_plan == null) {
                      _map?.animateCamera(CameraUpdate.tiltTo(_homeTilt));
                    }
                  }),
                  choice<String>(tr('Langue', 'Language'), const [
                    ('auto', null, 'Auto'),
                    ('fr', null, 'Français'),
                    ('en', null, 'English'),
                  ], L10n.choice, (v) {
                    update(() => L10n.apply(v));
                    _settings.setLanguage(v);
                  }),
                ]),
                _settingsGroup(ctx, tr('Sur la carte', 'On the map'), [
                SwitchListTile(
                  contentPadding: _linePadding,
                  secondary: const IconTile(Icons.traffic),
                  title: Text(tr('Bouchons et routes barrées', 'Jams and closed roads')),
                  value: _trafficLayer,
                  onChanged: (v) {
                    update(() => _trafficLayer = v);
                    _settings.setTrafficLayer(v);
                    final map = _map;
                    if (_styleReady && map != null && (Demo.enabled || Config.tomtomKey.isNotEmpty)) {
                      MapOverlays.setTrafficVisible(map, v, demo: Demo.enabled);
                    }
                    if (v) _checkTraffic();
                  },
                ),
                SwitchListTile(
                  contentPadding: _linePadding,
                  secondary: const IconTile(Icons.warning_rounded),
                  title: Text(tr('Zones de danger', 'Danger zones')),
                  value: _dangerLayer,
                  onChanged: (v) {
                    update(() => _dangerLayer = v);
                    _settings.setDangerLayer(v);
                    final map = _map;
                    if (_styleReady && map != null) MapOverlays.setDangerVisible(map, _dangerLinesVisible);
                  },
                ),
                ]),
                _settingsGroup(ctx, tr('Trajets', 'Trips'), [
                SwitchListTile(
                  contentPadding: _linePadding,
                  secondary: const IconTile(Icons.toll),
                  title: Text(tr('Tenir compte du prix des péages', 'Take toll prices into account')),
                  subtitle: Text(tr('Un péage doit faire gagner assez de temps : 1 € = ${secondsPerEuro ~/ 60} min',
                      'A toll must save enough time: €1 = ${secondsPerEuro ~/ 60} min')),
                  value: _tollAware,
                  onChanged: (v) {
                    update(() => _tollAware = v);
                    _settings.setTollAware(v);
                  },
                ),
                SwitchListTile(
                  contentPadding: _linePadding,
                  secondary: const IconTile(Icons.timer),
                  title: Text(tr('Apprendre mes temps de trajet', 'Learn my driving times')),
                  subtitle: Text(_paceText(DrivingPace.current)),
                  value: DrivingPace.current.enabled,
                  onChanged: (v) {
                    update(() => DrivingPace.current.enabled = v);
                    DrivingPace.current.save();
                    if (!v) {
                      _paceRecorder
                        ..stop()
                        ..take();
                    }
                  },
                ),
                if (DrivingPace.current.stats.isNotEmpty)
                  TextButton.icon(
                    icon: const Icon(Icons.restart_alt),
                    label: Text(tr('Oublier ce qui est appris', 'Forget what was learned')),
                    onPressed: () {
                      update(DrivingPace.current.stats.clear);
                      DrivingPace.current.save();
                      _paceRecorder.take();
                    },
                  ),
                ]),
                _settingsGroup(ctx, tr('Cartes hors ligne', 'Offline maps'), [
                  const OfflineMapsTile(padding: _linePadding),
                ]),
                _settingsGroup(ctx, tr('Autres', 'Other'), [
                ListTile(
                  contentPadding: _linePadding,
                  leading: const IconTile(Icons.thumbs_up_down),
                  title: Text(tr('Routes notées', 'Rated roads')),
                  subtitle: Text(tr('Jolies ou moches, à envoyer après le trajet', 'Pretty or dull, to send after the trip')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(ctx).push(MaterialPageRoute<void>(
                    builder: (_) => RoadMarksScreen(store: _roadMarks, locate: _locateMark),
                  )),
                ),
                ListTile(
                  contentPadding: _linePadding,
                  leading: const IconTile(Icons.key),
                  title: Text(tr('Clé TomTom', 'TomTom key')),
                  subtitle: Text(Config.tomtomKey.isEmpty
                      ? tr('Aucune : pas de trafic en direct', 'None: no live traffic')
                      : tr('Enregistrée sur ce téléphone', 'Saved on this phone')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await _editTomtomKey();
                    if (ctx.mounted) setSheet(() {});
                  },
                ),
                ]),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      if (!mounted) return;
      if (_navigating) {
        if (_routeSettings() != before) _applySettingsWhileDriving(detourBefore);
        return;
      }
      // Nine routes cost many TomTom requests: only when it changes something.
      if (_destination != null && (_plan == null || _routeSettings() != before)) {
        _computeRoute();
      }
    });
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    if (Look.night.value != _night) {
      // Settings, dialogs and the other screens follow the map.
      WidgetsBinding.instance.addPostFrameCallback((_) => Look.night.value = _night);
    }
    return Theme(
      data: Look.theme(night: _night),
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            MapLibreMap(
              key: ValueKey(
                (_night, _mapRevision),
              ), // reload the style when switching day/night
              styleString: Demo.enabled
                  ? Demo.style(_night)
                  : MapStyle(_night).json(),
              // The map is rebuilt on every day/night switch (possibly while
              // driving), so start from the current position, not a fixed
              // point, and keep following the car when navigating.
              initialCameraPosition: CameraPosition(
                target: _position == null
                    ? LatLng(Config.defaultPosition.lat, Config.defaultPosition.lon)
                    : LatLng(_position!.lat, _position!.lon),
                zoom: _navigating ? (_driveView?.zoom ?? 16) : (_position == null ? 8 : _homeZoom),
                tilt: _navigating ? (_driveView?.tilt ?? 0) : (_position == null || _plan != null ? 0 : _homeTilt),
              ),
              // Compass below the search bar / guidance banner, not under it.
              // Our own compass (below), same on iPhone and in the web preview.
              compassEnabled: false,
              myLocationEnabled: !Demo.enabled,
              myLocationRenderMode: MyLocationRenderMode.gps,
              // The car: the orange arrow of the app icon on a round ground.
              myLocationStyle: MyLocationStyle(
                fillColor: _night ? Look.onOrange : Colors.white,
                bearingColor: Look.orange,
                accuracyColor: Look.orange,
                pulseEnabled: false,
              ),
              myLocationTrackingMode: _navigating && _following
                  ? MyLocationTrackingMode.trackingGps
                  : MyLocationTrackingMode.none,
              onCameraTrackingDismissed: () {
                if (_navigating && _following) setState(() => _following = false);
              },
              trackCameraPosition: true,
              onMapCreated: (c) {
                _map = c;
                _styleReady = false;
                c.addListener(() {
                  final b = c.cameraPosition?.bearing ?? 0;
                  if (mounted && (b - _bearing).abs() > 1) setState(() => _bearing = b);
                });
              },
              onStyleLoadedCallback: _onStyleLoaded,
              onMapLongClick: (_, latLng) => _selectDestination(
                Place(
                  tr('Point sur la carte', 'Point on the map'),
                  '',
                  LatLon(latLng.latitude, latLng.longitude),
                ),
              ),
            ),
            if (!_tripSearch) _buildCompass(),
            // Under the search results, which may reach it with the phone on its side.
            if (_navigating || (_speedKmh ?? 0) > 5) _buildSpeed(),
            SafeArea(
              child: !_navigating
                  ? _buildSearchTop()
                  : _tripSearch
                      ? _buildTripSearch()
                      : _buildNavigationTop(),
            ),
            if (_alertText != null && !_tripSearch) _buildAlert(),
            // Kept for the whole zone, under the red alert when both show.
            if (_navigating && _zoneText != null && !_tripSearch)
              Positioned(
                top: MediaQuery.of(context).padding.top + (_alertText == null ? 118 : 176),
                left: 12,
                right: _bannerRight,
                child: MapBanner(color: const Color(dangerZoneColor), text: _zoneText!),
              ),
            if (_navigating && !_following) _buildRecenterButton(),
            if (_navigating && !_tripSearch) _buildTripButtons(),
            if (_navigating && !_tripSearch && _mode == RouteMode.chill) _buildRoadMarkButton(),
            if (_offlineStatus != null)
              Positioned(
                left: 24,
                right: 24,
                top:
                    MediaQuery.of(context).padding.top +
                    (_navigating ? 200 : 80),
                child: Material(
                  borderRadius: BorderRadius.circular(Look.blockRadius),
                  elevation: 4,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(_offlineStatus!),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_nextDestination case final next?)
                      _buildNext(next)
                    else if (_navigating && _proposal != null)
                      _buildProposal(_proposal!),
                    if (_interrupted case final trip? when !_navigating) _buildResume(trip),
                    if (!_addingStop) _buildBottom(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchTop() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(28),
            child: Row(
              children: [
                if (_placeSearch)
                  IconButton(
                    icon: const Icon(Icons.arrow_back),
                    tooltip: tr('Retour au trajet', 'Back to the trip'),
                    onPressed: _closePlaceSearch,
                  )
                else ...[
                  const SizedBox(width: 16),
                  const Icon(Icons.search, color: Look.orange),
                ],
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    focusNode: _searchFocus,
                    onChanged: _onSearchChanged,
                    onSubmitted: _onSearchSubmitted,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: _addingStop ? tr('Quelle étape ?', 'Which stop?') : tr('Où va-t-on ?', 'Where to?'),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 16,
                      ),
                    ),
                  ),
                ),
                if (_searching)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (!_placeSearch && (_destination != null || _searchCtrl.text.isNotEmpty))
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: _clearRoute,
                  ),
                IconButton(
                  icon: const Icon(Icons.tune),
                  onPressed: _openSettings,
                ),
              ],
            ),
          ),
          if (!Demo.enabled && Config.tomtomKey.isEmpty && _destination == null && _results.isEmpty)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: ListTile(
                leading: const Icon(Icons.key),
                title: Text(tr('Ajoute ta clé TomTom pour avoir le trafic', 'Add your TomTom key to get live traffic')),
                onTap: _editTomtomKey,
              ),
            ),
          if (_trafficRefusal != null && _trafficLayer && _destination == null && _results.isEmpty)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(tr(
                  'Bouchons et routes barrées indisponibles : TomTom refuse (erreur $_trafficRefusal).',
                  'Jams and closed roads unavailable: TomTom refuses (error $_trafficRefusal).',
                )),
              ),
            ),
          if (_searchMessage != null && _results.isEmpty)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_searchMessage!),
              ),
            )
          else if (_results.isNotEmpty)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.5),
                child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final r in _results)
                    ListTile(
                      leading: const Icon(Icons.place_outlined),
                      title: Text(r.name),
                      subtitle: r.subtitle.isEmpty ? null : Text(r.subtitle),
                      onTap: () {
                        _addRecent(r);
                        _selectDestination(r);
                      },
                    ),
                ],
              ),
              ),
            )
          else if ((_destination == null || _placeSearch) &&
              _searchFocus.hasFocus &&
              _searchCtrl.text.trim().length < 3 &&
              _recent.isNotEmpty)
            _buildRecent()
          else if (_destination == null || _placeSearch)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                children: [
                  GestureDetector(
                    onLongPress: _home == null
                        ? null
                        : () => _removeFavorite(_home!),
                    child: ActionChip(
                      avatar: Icon(
                        _home == null ? Icons.add_home_outlined : Icons.home,
                        size: 18,
                      ),
                      label: Text(_homeLabel),
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      elevation: 3,
                      onPressed: _onHomeTap,
                    ),
                  ),
                  for (final f in _favorites.where((f) => f != _home))
                    GestureDetector(
                      onLongPress: () => _removeFavorite(f),
                      child: ActionChip(
                        avatar: const Icon(Icons.star, size: 18),
                        label: Text(f.name),
                        backgroundColor: Theme.of(context).colorScheme.surface,
                        elevation: 3,
                        onPressed: () => _selectDestination(f),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Last searched destinations, shown while the search field is focused.
  Widget _buildRecent() {
    // Part of the search field: elsewhere, a click takes the focus away, and
    // the list would vanish before the click ends (computers, web preview).
    return TextFieldTapRegion(
      child: Card(
        margin: const EdgeInsets.only(top: 8),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.5,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  tr('Destinations récentes', 'Recent destinations'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
              for (final r in _recent)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.history),
                  title: Text(r.name),
                  subtitle: r.subtitle.isEmpty ? null : Text(r.subtitle),
                  onTap: () {
                    _addRecent(r);
                    _selectDestination(r);
                  },
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: tr('Retirer', 'Remove'),
                    onPressed: () async {
                      final list = await _recentStore.remove(r);
                      if (mounted) setState(() => _recent = list);
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addRecent(Place p) async {
    final list = await _recentStore.add(p);
    if (mounted) setState(() => _recent = list);
  }

  /// Search during a trip: the next turn stays in sight, on one line that
  /// also carries the alerts. It never changes height: results must not move
  /// under the finger when an alert comes up.
  Widget _buildTripSearch() {
    final g = _guidance;
    final scheme = Look.theme(night: _night).colorScheme;
    final alert = _alertText != null || _zoneText != null;
    final color = _alertText != null
        ? Look.alert
        : _zoneText != null
            ? const Color(dangerZoneColor)
            : scheme.surface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Material(
            color: color,
            elevation: 4,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(children: [
                ManeuverTile(g?.next, size: 40),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${g == null ? '…' : formatDistance(math.max(0, g.distanceToNext))} · '
                    '${_alertText ?? _zoneText ?? g?.next?.message ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: alert ? Colors.white : scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ]),
            ),
          ),
        ),
        _buildSearchTop(),
      ],
    );
  }

  Widget _buildNavigationTop() {
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: NavigationBanner(_guidance),
      ),
    );
  }

  /// Right margin of the alert banners: leaves the compass visible and, with
  /// the phone on its side, the road in the middle too.
  double get _bannerRight {
    final screen = MediaQuery.of(context).size;
    return screen.width > screen.height ? math.max(64, screen.width / 2 + 60) : 64;
  }

  Widget _buildAlert() {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 118,
      left: 12,
      right: _bannerRight,
      child: MapBanner(color: Look.alert, text: _alertText!),
    );
  }

  Widget _buildProposal(RoutePlan p) {
    final saving = _remainingSeconds() - p.chosen.travelTimeSeconds;
    final current = _plan?.chosen;
    final jam = (current?.trafficDelaySeconds ?? 0) - p.chosen.trafficDelaySeconds;
    final toll = current == null ? 0.0 : extraToll(current, p.chosen);
    final about = (current?.toll?.estimated ?? false) || (p.chosen.toll?.estimated ?? false) ? '≈ ' : '';
    final price = '$about${_euros(toll.abs())}';
    final longer = formatDuration(math.max(0, -saving));
    final String text;
    if (saving >= 60) {
      text = tr('Itinéraire plus rapide : ${formatDuration(saving)} de gagnées',
              'Faster route: saves ${formatDuration(saving)}') +
          (toll == 0
              ? ''
              : toll > 0
                  ? tr(', $price de péage en plus', ', $price more toll')
                  : tr(', $price de péage en moins', ', $price less toll'));
    } else if (toll < 0 && jam < 180) {
      text = tr('$price de péage en moins (+$longer de route)', '$price less toll (+$longer of driving)');
    } else {
      text = tr('Évite ${formatDuration(jam)} de bouchon (+$longer de route)',
              'Avoids ${formatDuration(jam)} of traffic (+$longer of driving)') +
          (toll == 0
              ? ''
              : toll > 0
                  ? tr(', $price de péage en plus', ', $price more toll')
                  : tr(', $price de péage en moins', ', $price less toll'));
    }
    return _sheet(
      Row(
        children: [
          const Icon(Icons.alt_route),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(onPressed: _dismissProposal, child: Text(tr('Ignorer', 'Ignore'))),
          FilledButton(
            onPressed: _acceptProposal,
            child: Text(tr('Accepter', 'Accept')),
          ),
        ],
      ),
    );
  }

  /// Current speed and legal limit (bottom-left, like Waze).
  Widget _buildSpeed() {
    final g = _guidance;
    final limit = (_navigating && g != null)
        ? _plan?.chosen.speedLimitAt(g.alongMeters)
        : null;
    final speed = (_speedKmh ?? 0).round();
    final over = limit != null && speed > limit;
    final scheme = Look.theme(night: _night).colorScheme;
    return Positioned(
      left: 16,
      bottom:
          MediaQuery.of(context).padding.bottom + (_plan != null ? 130 : 24) + _stopLine,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Material(
            shape: const CircleBorder(),
            elevation: 6,
            // Explicit colours: this context is above the map's day/night theme.
            color: over ? Look.alert : scheme.surface,
            child: SizedBox(
              width: 74,
              height: 74,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '$speed',
                    style: TextStyle(
                      fontSize: 29,
                      height: 1.05,
                      fontWeight: FontWeight.w700,
                      color: over ? Colors.white : scheme.onSurface,
                    ),
                  ),
                  Text(
                    'km/h',
                    style: TextStyle(
                      fontSize: 11,
                      color: over ? Colors.white : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (limit != null) ...[
            const SizedBox(width: 8),
            Container(
              width: 52,
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFD32F2F), width: 6),
              ),
              child: Text(
                '$limit',
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottom() {
    if (_error != null) {
      return _sheet(
        Row(
          children: [
            const Icon(Icons.error_outline),
            const SizedBox(width: 8),
            Expanded(child: Text(_error!)),
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => setState(() => _error = null),
            ),
          ],
        ),
      );
    }
    if (_loading && _plan == null) {
      return _sheet(
        Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(tr('Calcul du trajet…', 'Calculating route…')),
          ],
        ),
      );
    }
    final plan = _plan;
    if (plan == null) return const SizedBox.shrink();
    final r = plan.chosen;

    if (_navigating) {
      final remaining = _guidance?.remainingMeters ?? r.lengthMeters;
      final secs = _remainingSeconds();
      return _sheet(Column(mainAxisSize: MainAxisSize.min, children: [
        if (_stops.firstOrNull case final stop?) _buildNextStop(stop, r),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // On one line: the buttons above the card count on its height.
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${tr('Arrivée', 'Arrival')} ${_clock(secs)}',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Text(
                    '${formatDuration(secs)} · ${formatDistance(remaining)}',
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(right: 12),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            if (_tollPlan != null)
              IconButton(
                isSelected: _tollSaverOn,
                icon: const Icon(Icons.savings_outlined),
                selectedIcon: const Icon(Icons.savings),
                tooltip: _tollSaverOn
                    ? tr('Désactiver le péage malin', 'Turn off toll saver')
                    : '${tr('Activer le péage malin', 'Turn on toll saver')} (${_euros(_tollPlan!.saving)})',
                onPressed: () => setState(() => _tollSaverOn = !_tollSaverOn),
              ),
            PopupMenuButton<RouteMode>(
              tooltip: tr('Changer de mode', 'Change mode'),
              initialValue: _mode,
              onSelected: _changeModeWhileDriving,
              itemBuilder: (_) => [
                for (final m in RouteMode.values)
                  PopupMenuItem(value: m, child: Text(_modeName(m))),
              ],
              child: Chip(
                label: Text(_modeName(_mode)),
                avatar: const Icon(Icons.swap_horiz, size: 18),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              onPressed: _stopNavigation,
              child: Text(tr('Arrêter', 'Stop')),
            ),
          ],
        ),
      ]));
    }

    final extra = plan.extraSeconds;
    final dest = _destination;
    return _sheet(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, stop) in _stops.indexed) _buildStopRow(i, stop),
          Row(
            children: [
              Expanded(
                child: Text(
                  dest?.name ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (dest != null &&
                  !_favorites.any(
                    (f) => f.position.toString() == dest.position.toString(),
                  ))
                IconButton(
                  icon: const Icon(Icons.star_border),
                  tooltip: tr('Ajouter aux favoris', 'Add to favourites'),
                  onPressed: () => _addFavorite(dest),
                ),
              IconButton(
                icon: const Icon(Icons.download_for_offline_outlined),
                tooltip: tr('Garder la carte hors ligne', 'Keep map offline'),
                onPressed: () => _downloadOffline(r),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: tr('Annuler le trajet', 'Cancel trip'),
                onPressed: _clearRoute,
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (plan.options.length > 1)
            _buildRouteChoices(plan)
          else
            Text(
              '${formatDuration(r.travelTimeSeconds)} · ${formatDistance(r.lengthMeters)}',
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: PillChoice<RouteMode>(
              choices: [
                (RouteMode.normal, Icons.directions_car, _modeName(RouteMode.normal)),
                (RouteMode.chill, Icons.landscape, _modeName(RouteMode.chill)),
              ],
              selected: _mode,
              onChanged: _loading ? null : _switchMode,
            ),
          ),
          // Same height with and without: nothing moves under the finger.
          SizedBox(height: 8, child: _loading ? const Center(child: LinearProgressIndicator(minHeight: 3)) : null),
          _buildAvoidOptions(),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (!identical(r, plan.fastest))
                Chip(
                  label: Text(
                    extra <= 60
                        ? tr('aussi rapide', 'as fast')
                        : tr('+${formatDuration(extra)} vs rapide', '+${formatDuration(extra)} vs fastest'),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              if ((r.motorwayShare * 100).round() >= 5)
              Chip(
                label: Text('${(r.motorwayShare * 100).round()} % ${tr('autoroute', 'motorway')}'),
                visualDensity: VisualDensity.compact,
              ),
              if (r.trafficDelaySeconds > 60)
                Chip(
                  label: Text(
                    '${tr('trafic', 'traffic')} +${formatDuration(r.trafficDelaySeconds)}',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              if (r.ownEngine)
                const Chip(
                  avatar: Icon(Icons.alt_route, size: 16),
                  label: Text('moteur LZRS'),
                  visualDensity: VisualDensity.compact,
                ),
              if (r.hasToll)
                Chip(
                  label: Text('${tr('péage', 'toll')} ${_tollText(r)}'.trim()),
                  visualDensity: VisualDensity.compact,
                ),
              if (r.controls != null)
                Chip(
                  avatar: const Icon(Icons.traffic, size: 16),
                  label: Text(
                    '${r.controls!.signals} ${tr('feux', 'lights')} · ${r.controls!.stops} stops',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          ?_buildTollSaver(),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              onPressed: _loading && !_firstShown ? null : _startNavigation,
              icon: const Icon(Icons.navigation),
              label: Text(tr('Démarrer', 'Start')),
            ),
          ),
        ],
      ),
    );
  }

  /// Tolls and ferries change both modes, which are then recomputed.
  void _setAvoid(RouteAvoid a) {
    setState(() {
      _avoids = {
        for (final m in RouteMode.values)
          m: m == _mode
              ? a
              : (_avoids[m] ?? const RouteAvoid()).copyWith(tolls: a.tolls, ferries: a.ferries),
      };
    });
    _computeRoute();
  }

  /// Mode buttons before departure: the plan is already there (computed
  /// with the other one), otherwise it is computed now.
  void _switchMode(RouteMode mode) {
    setState(() => _mode = mode);
    _settings.setRouteMode(mode.name);
    final ready = _plans[mode];
    if (ready != null) {
      _applyPlan(ready, fit: true);
    } else {
      _computeRoute();
    }
  }

  /// Clock time in [seconds] from now.
  String _clock(int seconds) {
    final t = DateTime.now().add(Duration(seconds: seconds));
    return '${t.hour}${L10n.en ? ':' : 'h'}${t.minute.toString().padLeft(2, '0')}';
  }

  /// While driving: when the next stop is reached, and a way to give it up.
  Widget _buildNextStop(Place stop, RouteResult r) {
    final at = r.nextStopMeters(_stops.length);
    final time = at == null ? '' : ' ${_clock(r.secondsLeft(_guidance?.alongMeters ?? 0, to: at))}';
    return SizedBox(
      height: _stopLineHeight,
      child: Row(
        children: [
          const Icon(Icons.location_on, size: 20, color: Look.orange),
          const SizedBox(width: 6),
          Expanded(
            child: Text('${tr('Étape', 'Stop')}$time · ${stop.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            tooltip: tr("Retirer l'étape", 'Remove stop'),
            onPressed: _skipStop,
          ),
        ],
      ),
    );
  }

  /// Before departure: stop number [i], with what changes it.
  Widget _buildStopRow(int i, Place stop) {
    return Row(
      children: [
        const Icon(Icons.location_on, size: 20, color: Look.orange),
        const SizedBox(width: 6),
        Expanded(child: Text(stop.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (i == 0 && _stops.length > 1)
          IconButton(
            icon: const Icon(Icons.swap_vert),
            tooltip: tr("Changer l'ordre", 'Swap order'),
            onPressed: _loading ? null : () => _setStops(_stops.reversed.toList()),
          ),
        IconButton(
          icon: const Icon(Icons.close),
          tooltip: tr("Retirer l'étape", 'Remove stop'),
          onPressed: _loading ? null : () => _setStops([..._stops]..removeAt(i)),
        ),
      ],
    );
  }

  /// Per-trip choices: tolls, and ferries (e.g. the Royan bac). In Chill one
  /// two-sided button: no tolls (free motorways may still be used), or a mix
  /// with any motorway. There is no "no motorway" choice: what Alban wants to
  /// avoid is paying.
  Widget _buildAvoidOptions() {
    Widget chip(String label, bool on, RouteAvoid Function(bool) next) => FilterChip(
          label: Text(label),
          selected: on,
          visualDensity: VisualDensity.compact,
          onSelected: _loading
              ? null
              : (v) {
                  _setAvoid(next(v));
                },
        );
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        if (_stops.length < maxStops)
          ActionChip(
            avatar: const Icon(Icons.add_location_alt_outlined, size: 18),
            label: Text(tr('Étape', 'Stop')),
            tooltip: tr('Ajouter une étape', 'Add a stop'),
            visualDensity: VisualDensity.compact,
            onPressed: _loading ? null : _openPlaceSearch,
          ),
        if (_mode != RouteMode.chill)
          chip(tr('Sans péage', 'No tolls'), _avoid.tolls, (v) => _avoid.copyWith(tolls: v)),
        chip(tr('Sans ferry', 'No ferries'), _avoid.ferries, (v) => _avoid.copyWith(ferries: v)),
        if (_mode == RouteMode.chill)
          SizedBox(
            width: double.infinity,
            child: PillChoice<bool>(
              height: 40,
              choices: [
                (true, null, tr('Sans péage', 'No tolls')),
                (false, null, tr('Mix autoroute', 'Motorway mix')),
              ],
              selected: _avoid.tolls,
              onChanged: _loading ? null : (v) => _setAvoid(_avoid.copyWith(tolls: v, motorways: false)),
            ),
          )
      ],
    );
  }

  /// Up to 3 routes side by side (Waze-style): tap one to take it.
  Widget _buildRouteChoices(RoutePlan plan) {
    final options = plan.options;
    // Exactly one card is "fastest", even when two are within a minute.
    final fastest = options.reduce((a, b) => b.travelTimeSeconds < a.travelTimeSeconds ? b : a);
    final best = fastest.travelTimeSeconds;
    final scheme = Look.theme(night: _night).colorScheme;
    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Builder(builder: (_) {
              final o = options[i];
              final selected = identical(o, plan.chosen);
              final extra = o.travelTimeSeconds - best;
              final motorway = (o.motorwayShare * 100).round();
              return InkWell(
                borderRadius: BorderRadius.circular(Look.blockRadius),
                onTap: () => _chooseRoute(o),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Look.blockRadius),
                    color: selected ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                    // Same width when not selected: the text does not move.
                    border: Border.all(color: selected ? Look.orange : Colors.transparent, width: 2.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatDuration(o.travelTimeSeconds),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(formatDistance(o.lengthMeters), style: const TextStyle(fontSize: 13)),
                      Opacity(opacity: 0.75, child: Text(
                        identical(o, fastest)
                            ? tr('le + rapide', 'fastest')
                            : extra < 60
                                ? tr('quasi pareil', 'about the same')
                                : '+${formatDuration(extra)}',
                        style: const TextStyle(fontSize: 12),
                      )),
                      if (o.hasToll && (o.toll?.euros ?? 0) > 0)
                        Opacity(opacity: 0.75, child: Text(_tollText(o), style: const TextStyle(fontSize: 12))),
                      if (o.scenery?.prettiness case final pretty?)
                        Opacity(opacity: 0.75, child: Text(
                          tr('jolie à ${(pretty * 100).round()} %', '${(pretty * 100).round()} % scenic'),
                          style: const TextStyle(fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )),
                      if (motorway >= 5)
                        Opacity(opacity: 0.75, child: Text(
                          '$motorway % ${tr('autoroute', 'motorway')}',
                          style: const TextStyle(fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )),
                    ],
                  ),
                ),
              );
            }),
          ),
        ],
      ],
    );
  }

  Widget _sheet(Widget child) => Padding(
    padding: const EdgeInsets.all(12),
    child: Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(Look.cardRadius),
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
  );
}

/// North needle (orange) and south needle (grey), with an "N".
class _CompassPainter extends CustomPainter {
  final bool night;
  const _CompassPainter({required this.night});

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width * 0.32;
    final north = Path()
      ..moveTo(c.dx, c.dy - r)
      ..lineTo(c.dx + r * 0.32, c.dy)
      ..lineTo(c.dx - r * 0.32, c.dy)
      ..close();
    final south = Path()
      ..moveTo(c.dx, c.dy + r)
      ..lineTo(c.dx + r * 0.32, c.dy)
      ..lineTo(c.dx - r * 0.32, c.dy)
      ..close();
    canvas.drawPath(north, Paint()..color = Look.orange);
    canvas.drawPath(south, Paint()..color = Look.theme(night: night).colorScheme.onSurfaceVariant);
    final tp = TextPainter(
      text: TextSpan(
        text: 'N',
        style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Look.theme(night: night).colorScheme.onSurface),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - r - tp.height + 1));
  }

  @override
  bool shouldRepaint(_CompassPainter old) => old.night != night;
}
