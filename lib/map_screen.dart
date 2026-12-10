import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'config.dart';
import 'geo.dart';
import 'navigation.dart';
import 'services/favorites.dart';
import 'services/geocoding.dart';
import 'services/offline_routing.dart';
import 'services/routing.dart';
import 'services/danger_zones.dart';
import 'services/offline_auto.dart';
import 'services/signals.dart';
import 'services/tolls.dart';
import 'services/traffic_jams.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _routing = RoutingService(null, SignalsService(), OfflineRouter(), TrafficJamsService());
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
  final _beepPlayer = AudioPlayer();
  double? _autoZoom;
  final _searchCtrl = TextEditingController();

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
  String? _offlineStatus;
  StreamSubscription<Position>? _positionSub;

  // Settings
  RouteMode _mode = RouteMode.normal;
  int _detourMinutes = Config.defaultDetourMinutes;
  bool _trafficLayer = true;

  // Search and favourites
  List<Place> _results = [];
  List<Place> _favorites = [];
  Timer? _debounce;

  // Route
  Place? _destination;
  RoutePlan? _plan;
  bool _loading = false;
  String? _error;

  // Navigation
  bool _navigating = false;
  GuidanceState? _guidance;
  Timer? _rerouteTimer;
  int _offRouteCount = 0;
  bool _rerouting = false;
  final Set<int> _alerted = {};
  List<DangerZone> _zones = const [];
  final Set<int> _zoneAlerted = {};
  bool _inZone = false;
  String? _alertText;
  RoutePlan?
  _proposal; // faster route found while driving, waiting for the user
  Timer? _proposalTimer;
  DateTime? _navStart;
  int _plannedSeconds = 0;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    // Alerts mix with music and keep playing when the phone is locked.
    _beepPlayer.setAudioContext(AudioContext(
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: const {AVAudioSessionOptions.mixWithOthers, AVAudioSessionOptions.duckOthers},
      ),
    ));
    _beepPlayer.setReleaseMode(ReleaseMode.stop);
    _startLocation();
    // Automatic day/night switch.
    _nightTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      final n = Config.isNight(DateTime.now());
      if (n != _autoNight) setState(() => _autoNight = n);
    });
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _rerouteTimer?.cancel();
    _nightTimer?.cancel();
    _debounce?.cancel();
    _wifiSub?.cancel();
    _beepPlayer.dispose();
    _proposalTimer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final mode = RouteMode.fromName(await _settings.routeMode());
    final detour = await _settings.detourMinutes(Config.defaultDetourMinutes);
    final traffic = await _settings.trafficLayer();
    final themeMode = await _settings.themeMode();
    final favs = await _favoritesStore.load();
    if (!mounted) return;
    setState(() {
      _mode = mode;
      _detourMinutes = detour;
      _trafficLayer = traffic;
      _themeMode = themeMode;
      _favorites = favs;
    });
    _runOfflineAuto();
    _wifiSub = _offlineAuto.wifiChanges.listen((wifi) {
      if (wifi) _runOfflineAuto();
    });
  }

  // ---------------------------------------------------------------- Position

  Future<void> _startLocation() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      setState(
        () => _error =
            'Autorise la localisation dans Réglages pour utiliser le GPS.',
      );
      return;
    }
    _positionSub = Geolocator.getPositionStream(
      // Keeps updating in the background (locked screen, other app in front)
      // so guidance and alerts continue; iOS shows the blue location pill.
      locationSettings: AppleSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 5,
        activityType: ActivityType.automotiveNavigation,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      ),
    ).listen(_onPosition);
  }

  void _onPosition(Position p) {
    final first = _position == null;
    _position = LatLon(p.latitude, p.longitude);
    final speed = p.speed >= 0 ? p.speed * 3.6 : null;
    if (speed != _speedKmh) setState(() => _speedKmh = speed);
    if (first && !_navigating) {
      _map?.moveCamera(
        CameraUpdate.newLatLngZoom(LatLng(p.latitude, p.longitude), 13),
      );
    }
    if (_navigating) {
      _updateGuidance();
      _updateAutoZoom();
    }
  }

  // ---------------------------------------------------------------- Map

  Future<void> _onStyleLoaded() async {
    final map = _map;
    if (map == null) return;
    _styleReady = true;
    await map.addSource(
      'traffic',
      RasterSourceProperties(
        tiles: [Config.trafficTiles(_night)],
        tileSize: 256,
        attribution: '© TomTom',
      ),
    );
    await map.addRasterLayer(
      'traffic',
      'traffic-layer',
      const RasterLayerProperties(rasterOpacity: 0.85),
    );
    await map.setLayerVisibility('traffic-layer', _trafficLayer);

    await map.addGeoJsonSource('route-alt', _lineGeoJson(null));
    await map.addLineLayer(
      'route-alt',
      'route-alt-layer',
      const LineLayerProperties(
        lineColor: '#9AA0A6',
        lineWidth: 5,
        lineOpacity: 0.8,
        lineCap: 'round',
        lineJoin: 'round',
      ),
    );
    await map.addGeoJsonSource('route', _lineGeoJson(null));
    await map.addLineLayer(
      'route',
      'route-casing',
      const LineLayerProperties(
        lineColor: '#0B57D0',
        lineWidth: 10,
        lineCap: 'round',
        lineJoin: 'round',
      ),
    );
    await map.addLineLayer(
      'route',
      'route-layer',
      const LineLayerProperties(
        lineColor: '#33CCFF',
        lineWidth: 6,
        lineCap: 'round',
        lineJoin: 'round',
      ),
    );
    await _drawRoute();
  }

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

  Future<void> _drawRoute() async {
    final map = _map;
    if (map == null || !_styleReady) return;
    final plan = _plan;
    final showAlt =
        plan != null && !_navigating && !identical(plan.chosen, plan.fastest);
    await map.setGeoJsonSource(
      'route-alt',
      _lineGeoJson(showAlt ? plan.fastest : null),
    );
    await map.setGeoJsonSource('route', _lineGeoJson(plan?.chosen));
  }

  Future<void> _fitRoute(RouteResult r) async {
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final p in r.points) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    await _map?.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLon),
          northeast: LatLng(maxLat, maxLon),
        ),
        left: 40,
        right: 40,
        top: 160,
        bottom: 300,
      ),
    );
  }

  // ---------------------------------------------------------------- Search

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final res = await _geocoding.search(q, near: _position);
      if (mounted && _searchCtrl.text == q) setState(() => _results = res);
    });
  }

  Future<void> _selectDestination(Place place) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _tollSaverOn = false;
      _tollDismissed = false;
      _tollPlan = null;
      _tollAlerted.clear();
      _destination = place;
      _results = [];
      _searchCtrl.text = place.name;
    });
    await _computeRoute(fit: true);
  }

  Future<void> _computeRoute({bool fit = false}) async {
    final from = _position;
    final to = _destination;
    if (to == null) return;
    if (from == null) {
      setState(() => _error = 'Position GPS pas encore disponible.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final plan = await _routing.plan(
        from,
        to.position,
        mode: _mode,
        maxDetourMinutes: _detourMinutes,
      );
      if (!mounted) return;
      await _applyPlan(plan, fit: fit);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _applyPlan(RoutePlan plan, {bool fit = false}) async {
    setState(() {
      _plan = plan;
      _alerted.clear();
      _zoneAlerted.clear();
      _zones = const [];
    });
    // Recompute the toll split when the route changes before departure; while
    // driving, keep the original suggestion (exiting makes the app reroute).
    if (!_navigating) _computeTollPlan();
    // Danger zones are computed in the background (camera list may download once).
    _dangerZones.zonesFor(plan.chosen).then((z) {
      if (mounted && identical(_plan, plan)) setState(() => _zones = z);
    });
    await _drawRoute();
    if (fit) await _fitRoute(plan.chosen);
  }

  void _clearRoute() {
    setState(() {
      _destination = null;
      _plan = null;
      _searchCtrl.clear();
    });
    _drawRoute();
  }

  // ---------------------------------------------------------------- Navigation

  void _startNavigation() {
    setState(() {
      _navigating = true;
      _offRouteCount = 0;
      _navStart = DateTime.now();
      _plannedSeconds = _plan?.chosen.travelTimeSeconds ?? 0;
    });
    _drawRoute();
    WakelockPlus.enable(); // keep the screen on while driving
    // Map turns with the direction of travel (course from GPS), heading-up.
    _map?.updateMyLocationTrackingMode(MyLocationTrackingMode.trackingGps);
    _autoZoom = null;
    final every = _mode == RouteMode.fast
        ? const Duration(minutes: 1)
        : Config.rerouteEvery;
    _rerouteTimer = Timer.periodic(every, (_) => _reroute());
    _updateGuidance();
  }

  void _stopNavigation() {
    _rerouteTimer?.cancel();
    WakelockPlus.disable();
    _map?.updateMyLocationTrackingMode(MyLocationTrackingMode.none);
    setState(() {
      _navigating = false;
      _guidance = null;
      _alertText = null;
      _inZone = false;
      _proposal = null;
    });
    _drawRoute();
  }

  /// Arrival summary: real trip time against the forecast at departure.
  void _showArrival() {
    final start = _navStart;
    if (start == null || !mounted) return;
    final real = DateTime.now().difference(start).inSeconds;
    final diff = real - _plannedSeconds;
    final diffText = diff.abs() < 60
        ? "pile à l'heure"
        : diff > 0
        ? '${formatDuration(diff)} de plus que prévu'
        : '${formatDuration(-diff)} de moins que prévu';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.flag),
        title: const Text('Arrivé !'),
        content: Text(
          'Durée réelle : ${formatDuration(real)}\n'
          'Prévue au départ : ${formatDuration(_plannedSeconds)}\n'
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

  /// Remaining time on the current route, from the share of distance left.
  int _remainingSeconds() {
    final r = _plan?.chosen;
    final g = _guidance;
    if (r == null || g == null || r.lengthMeters == 0) {
      return r?.travelTimeSeconds ?? 0;
    }
    return (r.travelTimeSeconds * g.remainingMeters / r.lengthMeters).round();
  }

  void _acceptProposal() {
    final p = _proposal;
    _proposalTimer?.cancel();
    setState(() => _proposal = null);
    if (p != null) _applyPlan(p);
  }

  void _dismissProposal() {
    _proposalTimer?.cancel();
    setState(() => _proposal = null);
  }

  /// Recalculation while driving.
  ///
  /// Off route (or mode changed): the new route is applied right away.
  /// Periodic traffic check: if a clearly different route saves at least
  /// 1 min, it is offered (accept / ignore); otherwise the current route is
  /// refreshed silently with the latest traffic.
  Future<void> _reroute({bool force = false}) async {
    if (_rerouting || !_navigating) return;
    final from = _position, to = _destination;
    if (from == null || to == null) return;
    _rerouting = true;
    try {
      final plan = await _routing.plan(
        from,
        to.position,
        mode: _mode,
        maxDetourMinutes: _detourMinutes,
      );
      if (!mounted || !_navigating) return;
      final current = _plan?.chosen;
      final saving = _remainingSeconds() - plan.chosen.travelTimeSeconds;
      final remaining =
          _guidance?.remainingMeters ?? current?.lengthMeters ?? 0;
      final sameRoute =
          remaining > 0 &&
          (plan.chosen.lengthMeters - remaining).abs() / remaining < 0.03;
      if (force || current == null || sameRoute || saving < 60) {
        if (force || sameRoute || current == null) await _applyPlan(plan);
        return;
      }
      _proposalTimer?.cancel();
      setState(() => _proposal = plan);
      _beep();
      _proposalTimer = Timer(const Duration(seconds: 20), () {
        if (mounted) setState(() => _proposal = null);
      });
    } catch (_) {
      // keep the current route when offline
    } finally {
      _rerouting = false;
      _offRouteCount = 0;
    }
  }

  void _changeModeWhileDriving(RouteMode mode) {
    setState(() => _mode = mode);
    _settings.setRouteMode(mode.name);
    _rerouteTimer?.cancel();
    final every = _mode == RouteMode.fast
        ? const Duration(minutes: 1)
        : Config.rerouteEvery;
    _rerouteTimer = Timer.periodic(every, (_) => _reroute());
    _reroute(force: true);
  }

  Future<void> _runOfflineAuto() async {
    Place? home;
    for (final f in _favorites) {
      if (f.name.toLowerCase() == _homeName.toLowerCase()) home = f;
    }
    await _offlineAuto.run(_favorites, home: home);
  }

  void _updateGuidance() {
    final pos = _position;
    final route = _plan?.chosen;
    if (pos == null || route == null) return;
    final g = GuidanceState.compute(pos, route);
    setState(() => _guidance = g);

    if (g.remainingMeters < 30) {
      _beep();
      _stopNavigation();
      _showArrival();
      return;
    }
    if (g.distanceToRoute > Config.offRouteMeters) {
      if (++_offRouteCount >= 3) _reroute(force: true);
    } else {
      _offRouteCount = 0;
    }
    _checkAlerts(g, route);
    _checkDangerZones(g);
    _checkTollStops();
  }

  /// Sound alert when approaching a reported slowdown on the route.
  void _checkAlerts(GuidanceState g, RouteResult route) {
    for (var i = 0; i < route.traffic.length; i++) {
      final t = route.traffic[i];
      final ahead = t.startMeters - g.alongMeters;
      if (ahead > 0 && ahead < 1500 && !_alerted.contains(i)) {
        _alerted.add(i);
        _beep();
        final delay = t.delaySeconds > 60
            ? ' (+${formatDuration(t.delaySeconds)})'
            : '';
        setState(
          () => _alertText =
              '${trafficLabel(t.kind)} dans ${formatDistance(ahead)}$delay',
        );
        Timer(const Duration(seconds: 12), () {
          if (mounted) setState(() => _alertText = null);
        });
      }
    }
  }

  /// Legal danger-zone alert: one beep when entering a zone, plus a banner
  /// while inside it. The camera position is never given.
  void _checkDangerZones(GuidanceState g) {
    var inside = false;
    for (var i = 0; i < _zones.length; i++) {
      final z = _zones[i];
      if (g.alongMeters >= z.startMeters - 100 &&
          g.alongMeters <= z.endMeters) {
        inside = true;
        if (_zoneAlerted.add(i)) _beep();
      }
    }
    if (inside != _inZone) setState(() => _inZone = inside);
  }

  void _beep() {
    _beepPlayer.stop();
    _beepPlayer.play(AssetSource('sounds/beep.wav')).catchError((_) {
      SystemSound.play(SystemSoundType.alert);
    });
    HapticFeedback.heavyImpact();
  }

  /// Zooms out at speed (motorway) and in at low speed (town), like Waze.
  void _updateAutoZoom() {
    final kmh = _speedKmh ?? 0;
    final zoom = kmh > 100
        ? 13.0
        : kmh > 70
            ? 14.0
            : kmh > 40
                ? 15.0
                : 16.0;
    if (zoom == _autoZoom) return;
    _autoZoom = zoom;
    _map?.animateCamera(CameraUpdate.zoomTo(zoom), duration: const Duration(milliseconds: 800));
  }

  // ---------------------------------------------------------------- Favourites

  Future<void> _addFavorite(Place place) async {
    final ctrl = TextEditingController(text: place.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ajouter aux favoris'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Maison, Boulot…'),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: ActionChip(
                avatar: const Icon(Icons.home, size: 18),
                label: const Text(_homeName),
                onPressed: () => Navigator.pop(ctx, _homeName),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    // Only one "Maison": a new one replaces the old one.
    final others = name.toLowerCase() == _homeName.toLowerCase()
        ? _favorites.where(
            (f) => f.name.toLowerCase() != _homeName.toLowerCase(),
          )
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
  }

  static const _homeName = 'Maison';

  Place? get _home {
    for (final f in _favorites) {
      if (f.name.toLowerCase() == _homeName.toLowerCase()) return f;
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
      const SnackBar(
        content: Text(
          'Cherche ton adresse (ou appui long sur la carte), puis touche ☆ et choisis « Maison ».',
        ),
        duration: Duration(seconds: 6),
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
          projectOnPolyline(s.position, route.points).alongMeters < g.alongMeters) {
        continue;
      }
      if (distanceMeters(pos, s.position) < 1500) {
        _tollAlerted.add(s.index);
        _beep();
        setState(() => _alertText = 'Péage malin : sors à ${s.name}, paie et reprends un ticket');
        Timer(const Duration(seconds: 20), () {
          if (mounted) setState(() => _alertText = null);
        });
      }
    }
  }

  String _euros(double v) => '${v.toStringAsFixed(2).replaceAll('.', ',')} €';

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
          label: Text('Péage malin (${_euros(plan.saving)})'),
        ),
      );
    }
    final names = plan.stops.map((s) => s.name).join(', ');
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFF9100).withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.savings_outlined),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _tollSaverOn
                  ? 'Péage malin activé : ${_euros(plan.saving)} économisés'
                  : 'Économiser ${_euros(plan.saving)} (+${formatDuration(plan.extraSeconds)})',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        Text('${_euros(plan.splitPrice)} au lieu de ${_euros(plan.fullPrice)}. '
            'Sors, paie et reprends un ticket à : $names.'),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          if (_tollSaverOn)
            TextButton(onPressed: () => setState(() => _tollSaverOn = false), child: const Text('Annuler'))
          else ...[
            TextButton(onPressed: () => setState(() => _tollDismissed = true), child: const Text('Non merci')),
            FilledButton.tonal(onPressed: () => setState(() => _tollSaverOn = true), child: const Text('Activer')),
          ],
        ]),
      ]),
    );
  }

  // ---------------------------------------------------------------- Offline map

  /// Downloads the map around the route (day and night styles) for areas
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
      await setOfflineTileCountLimit(100000);
      final styles = [Config.styleDay, Config.styleNight];
      for (var i = 0; i < styles.length; i++) {
        final step = i == 0 ? 'jour' : 'nuit';
        await downloadOfflineRegion(
          OfflineRegionDefinition(
            bounds: bounds,
            mapStyleUrl: styles[i],
            minZoom: 5,
            maxZoom: 14,
          ),
          metadata: {'name': '${_destination?.name ?? 'Trajet'} ($step)'},
          onEvent: (e) {
            if (!mounted) return;
            if (e is InProgress) {
              setState(
                () => _offlineStatus =
                    'Carte hors ligne ($step) : ${e.progress.round()} %',
              );
            }
          },
        );
      }
      if (mounted) {
        setState(
          () => _offlineStatus = 'Carte du trajet enregistrée hors ligne',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _offlineStatus = 'Téléchargement impossible : $e');
      }
    }
    Timer(const Duration(seconds: 5), () {
      if (mounted && (_offlineStatus?.startsWith('Carte du') ?? false)) {
        setState(() => _offlineStatus = null);
      }
    });
  }

  // ---------------------------------------------------------------- Settings

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void update(VoidCallback f) {
            setState(f);
            setSheet(() {});
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Réglages', style: Theme.of(ctx).textTheme.titleLarge),
                const Text('Mode Chill (petites routes)'),
                Text(
                  'Détour max accepté : ${_detourMinutes == 0 ? 'aucun' : '+$_detourMinutes min'}',
                ),
                Slider(
                  value: _detourMinutes.toDouble(),
                  min: 0,
                  max: 30,
                  divisions: 6,
                  label: '+$_detourMinutes min',
                  onChanged: (v) => update(() => _detourMinutes = v.round()),
                  onChangeEnd: (v) => _settings.setDetourMinutes(v.round()),
                ),
                const SizedBox(height: 8),
                const Text('Thème de la carte'),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'auto',
                      label: Text('Auto'),
                      icon: Icon(Icons.brightness_auto),
                    ),
                    ButtonSegment(
                      value: 'light',
                      label: Text('Clair'),
                      icon: Icon(Icons.light_mode),
                    ),
                    ButtonSegment(
                      value: 'dark',
                      label: Text('Sombre'),
                      icon: Icon(Icons.dark_mode),
                    ),
                  ],
                  selected: {_themeMode},
                  onSelectionChanged: (v) {
                    update(() => _themeMode = v.first);
                    _settings.setThemeMode(v.first);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Trafic en temps réel sur la carte'),
                  value: _trafficLayer,
                  onChanged: (v) {
                    update(() => _trafficLayer = v);
                    _settings.setTrafficLayer(v);
                    if (_styleReady) {
                      _map?.setLayerVisibility('traffic-layer', v);
                    }
                  },
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      if (_destination != null && !_navigating) _computeRoute();
    });
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final theme = _night
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);
    return Theme(
      data: theme,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            MapLibreMap(
              key: ValueKey(
                _night,
              ), // reload the style when switching day/night
              styleString: _night ? Config.styleNight : Config.styleDay,
              initialCameraPosition: const CameraPosition(
                target: LatLng(46.32, -0.46),
                zoom: 8,
              ),
              myLocationEnabled: true,
              myLocationRenderMode: MyLocationRenderMode.gps,
              trackCameraPosition: false,
              onMapCreated: (c) {
                _map = c;
                _styleReady = false;
              },
              onStyleLoadedCallback: _onStyleLoaded,
              onMapLongClick: (_, latLng) => _selectDestination(
                Place(
                  'Point sur la carte',
                  '',
                  LatLon(latLng.latitude, latLng.longitude),
                ),
              ),
            ),
            SafeArea(
              child: _navigating ? _buildNavigationTop() : _buildSearchTop(),
            ),
            if (_alertText != null) _buildAlert(),
            if (_navigating && _inZone && _alertText == null)
              Positioned(
                top: MediaQuery.of(context).padding.top + 130,
                left: 24,
                right: 24,
                child: Material(
                  color: const Color(0xFFFF9100),
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: Colors.black),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Zone de danger',
                            style: TextStyle(
                              color: Colors.black,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_navigating || (_speedKmh ?? 0) > 5) _buildSpeed(),
            if (_offlineStatus != null)
              Positioned(
                left: 24,
                right: 24,
                top:
                    MediaQuery.of(context).padding.top +
                    (_navigating ? 200 : 80),
                child: Material(
                  borderRadius: BorderRadius.circular(12),
                  elevation: 4,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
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
                    if (_navigating && _proposal != null)
                      _buildProposal(_proposal!),
                    _buildBottom(),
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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(28),
            child: Row(
              children: [
                const SizedBox(width: 16),
                const Icon(Icons.search),
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: _onSearchChanged,
                    decoration: const InputDecoration(
                      hintText: 'Où va-t-on ?',
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 16,
                      ),
                    ),
                  ),
                ),
                if (_destination != null)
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
          if (_results.isNotEmpty)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: Column(
                children: [
                  for (final r in _results)
                    ListTile(
                      leading: const Icon(Icons.place_outlined),
                      title: Text(r.name),
                      subtitle: r.subtitle.isEmpty ? null : Text(r.subtitle),
                      onTap: () => _selectDestination(r),
                    ),
                ],
              ),
            )
          else if (_destination == null)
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
                      label: const Text(_homeName),
                      onPressed: _onHomeTap,
                    ),
                  ),
                  for (final f in _favorites.where((f) => f != _home))
                    GestureDetector(
                      onLongPress: () => _removeFavorite(f),
                      child: ActionChip(
                        avatar: const Icon(Icons.star, size: 18),
                        label: Text(f.name),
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

  Widget _buildNavigationTop() {
    final g = _guidance;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Material(
        color: const Color(0xFF1E88E5),
        borderRadius: BorderRadius.circular(16),
        elevation: 6,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(
                maneuverIcon(g?.next?.maneuver),
                color: Colors.white,
                size: 56,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      g == null
                          ? '…'
                          : formatDistance(
                              g.distanceToNext
                                  .clamp(0, double.infinity)
                                  .toDouble(),
                            ),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (g?.next?.message.isNotEmpty ?? false)
                      Text(
                        g!.next!.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAlert() {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 130,
      left: 24,
      right: 24,
      child: Material(
        color: const Color(0xFFE53935),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              const Icon(Icons.warning_amber_rounded, color: Colors.white),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _alertText!,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProposal(RoutePlan p) {
    final saving = _remainingSeconds() - p.chosen.travelTimeSeconds;
    return _sheet(
      Row(
        children: [
          const Icon(Icons.alt_route),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Itinéraire plus rapide : ${formatDuration(saving)} de gagnées',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(onPressed: _dismissProposal, child: const Text('Ignorer')),
          FilledButton(
            onPressed: _acceptProposal,
            child: const Text('Accepter'),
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
    return Positioned(
      left: 16,
      bottom:
          MediaQuery.of(context).padding.bottom + (_plan != null ? 130 : 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Material(
            shape: const CircleBorder(),
            elevation: 6,
            color: over
                ? const Color(0xFFE53935)
                : Theme.of(context).colorScheme.surface,
            child: SizedBox(
              width: 68,
              height: 68,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '$speed',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: over ? Colors.white : null,
                    ),
                  ),
                  Text(
                    'km/h',
                    style: TextStyle(
                      fontSize: 11,
                      color: over ? Colors.white : null,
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
        const Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text('Calcul du trajet…'),
          ],
        ),
      );
    }
    final plan = _plan;
    if (plan == null) return const SizedBox.shrink();
    final r = plan.chosen;

    if (_navigating) {
      final remaining = _guidance?.remainingMeters ?? r.lengthMeters;
      final ratio = r.lengthMeters == 0 ? 0 : remaining / r.lengthMeters;
      final secs = (r.travelTimeSeconds * ratio).round();
      final eta = DateTime.now().add(Duration(seconds: secs));
      return _sheet(
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Arrivée ${eta.hour}h${eta.minute.toString().padLeft(2, '0')}',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    '${formatDuration(secs)} · ${formatDistance(remaining)}',
                  ),
                ],
              ),
            ),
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
                    ? 'Désactiver le péage malin'
                    : 'Activer le péage malin (${_euros(_tollPlan!.saving)})',
                onPressed: () => setState(() => _tollSaverOn = !_tollSaverOn),
              ),
            PopupMenuButton<RouteMode>(
              tooltip: 'Changer de mode',
              initialValue: _mode,
              onSelected: _changeModeWhileDriving,
              itemBuilder: (_) => [
                for (final m in RouteMode.values)
                  PopupMenuItem(value: m, child: Text(m.label)),
              ],
              child: Chip(
                label: Text(_mode.label),
                avatar: const Icon(Icons.swap_horiz, size: 18),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              onPressed: _stopNavigation,
              child: const Text('Arrêter'),
            ),
          ],
        ),
      );
    }

    final extra = plan.extraSeconds;
    final dest = _destination;
    return _sheet(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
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
                  tooltip: 'Ajouter aux favoris',
                  onPressed: () => _addFavorite(dest),
                ),
              IconButton(
                icon: const Icon(Icons.download_for_offline_outlined),
                tooltip: 'Garder la carte hors ligne',
                onPressed: () => _downloadOffline(r),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${formatDuration(r.travelTimeSeconds)} · ${formatDistance(r.lengthMeters)}',
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<RouteMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: RouteMode.fast,
                  label: Text('Rapide'),
                  icon: Icon(Icons.bolt),
                ),
                ButtonSegment(
                  value: RouteMode.normal,
                  label: Text('Normal'),
                  icon: Icon(Icons.directions_car),
                ),
                ButtonSegment(
                  value: RouteMode.chill,
                  label: Text('Chill'),
                  icon: Icon(Icons.landscape),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: _loading
                  ? null
                  : (v) {
                      setState(() => _mode = v.first);
                      _settings.setRouteMode(v.first.name);
                      _computeRoute();
                    },
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (!identical(r, plan.fastest))
                Chip(
                  label: Text(
                    extra <= 60
                        ? 'aussi rapide'
                        : '+${formatDuration(extra)} vs rapide',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              Chip(
                label: Text('${(r.motorwayShare * 100).round()} % autoroute'),
                visualDensity: VisualDensity.compact,
              ),
              if (r.trafficDelaySeconds > 60)
                Chip(
                  label: Text(
                    'trafic +${formatDuration(r.trafficDelaySeconds)}',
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
                const Chip(
                  label: Text('péage'),
                  visualDensity: VisualDensity.compact,
                ),
              if (r.controls != null)
                Chip(
                  avatar: const Icon(Icons.traffic, size: 16),
                  label: Text(
                    '${r.controls!.signals} feux · ${r.controls!.stops} stops',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          ?_buildTollSaver(),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _loading ? null : _startNavigation,
              icon: const Icon(Icons.navigation),
              label: const Text('Démarrer'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sheet(Widget child) => Padding(
    padding: const EdgeInsets.all(12),
    child: Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(20),
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
  );
}
