import 'package:material_ui/material_ui.dart';

import 'map_screen.dart';

void main() {
  runApp(const GpsPersoApp());
}

class GpsPersoApp extends StatelessWidget {
  const GpsPersoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GPS perso',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF33CCFF)),
      home: const MapScreen(),
    );
  }
}
