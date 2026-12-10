import 'package:material_ui/material_ui.dart';

import 'i18n.dart';
import 'map_screen.dart';
import 'services/favorites.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  L10n.apply(await SettingsStore().language());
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
