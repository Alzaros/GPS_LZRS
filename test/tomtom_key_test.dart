import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/config.dart';
import 'package:gps_lzrs/services/favorites.dart';
import 'package:gps_lzrs/tomtom_key_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the key typed on the phone is kept and wins over the fallback', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore();
    expect(await store.tomtomKey(''), '');
    expect(await store.tomtomKey('local'), 'local');
    await store.setTomtomKey('mine');
    expect(await store.tomtomKey('local'), 'mine');
    await store.setTomtomKey('');
    expect(await store.tomtomKey(''), '');
  });

  test('tiles use the key set while the app runs', () {
    final before = Config.tomtomKey;
    addTearDown(() => Config.tomtomKey = before);
    Config.tomtomKey = 'new-key';
    expect(Config.trafficTiles(false), contains('key=new-key&'));
    expect(Config.incidentTiles, endsWith('key=new-key'));
  });

  testWidgets('the dialog hides the key and returns it', (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              result = await showDialog<String>(context: context, builder: (_) => const TomtomKeyDialog()),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(result, 'abc');
  });
}
