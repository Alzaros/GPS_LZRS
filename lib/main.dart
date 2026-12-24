import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'config.dart';
import 'i18n.dart';
import 'map_screen.dart';
import 'services/driving_pace.dart';
import 'services/favorites.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    // Web preview: MapLibre GL JS ships with the page (web/maplibre), so the
    // map does not depend on a CDN and its worker stays same-origin.
    MapLibreMap.webLibrarySource = const MapLibreJsSource.urls(
      scriptUrl: './maplibre/maplibre-gl.mjs',
      styleUrl: './maplibre/maplibre-gl.css',
    );
  }
  final settings = SettingsStore();
  L10n.apply(await settings.language());
  Config.tomtomKey = await settings.tomtomKey(Config.buildKey);
  DrivingPace.current = await DrivingPace.load();
  runApp(const GpsPersoApp());
}

class GpsPersoApp extends StatelessWidget {
  const GpsPersoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GPS LZRS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF33CCFF)),
      home: const MapScreen(),
    );
  }
}
