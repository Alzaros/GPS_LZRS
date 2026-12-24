import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/i18n.dart';
import 'package:gps_lzrs/road_marks.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/offline_routing.dart';
import 'package:gps_lzrs/services/road_marks.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [meters] north of a fixed point.
LatLon north(double meters) => LatLon(46 + meters / 111195, -0.4);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    L10n.apply('fr');
  });

  test('the trail holds the last kilometer driven, in order', () {
    final trail = DrivenTrail();
    expect(trail.stretch, isNull);
    for (var m = 0.0; m <= 5000; m += 10) {
      trail.add(north(m));
    }
    final road = trail.stretch!;
    expect(cumulativeDistances(road).last, inInclusiveRange(1000, 1050));
    expect(distanceMeters(road.last, north(5000)), lessThan(45));
    expect(road.first.lat, lessThan(road.last.lat));
  });

  test('a GPS gap starts a new trail', () {
    final trail = DrivenTrail()
      ..add(north(0))
      ..add(north(100))
      ..add(north(3000));
    expect(trail.stretch, isNull);
    trail.add(north(3100));
    expect(cumulativeDistances(trail.stretch!).last, closeTo(100, 1));
  });

  test('marks survive storage and are sent oldest first', () async {
    final store = RoadMarkStore();
    final a = RoadMark(time: DateTime(2026, 12, 27, 14, 5), pretty: true, road: [north(0), north(100)]);
    final b = RoadMark(time: DateTime(2026, 12, 27, 14, 9), pretty: false, road: [north(200), north(300)]);
    await store.add(a);
    await store.add(b);
    final all = await store.load();
    expect([for (final m in all) m.pretty], [false, true]);
    final lines = roadMarksText(all).split('\n');
    expect(lines[1], '2026-12-27T14:05 | pretty | 46.0009, -0.4000 | 46.00000,-0.40000 46.00090,-0.40000');
    expect(lines[2], startsWith('2026-12-27T14:09 | dull | '));
    await store.update(a.located(roadName: 'D 129', town: 'Aulnay'));
    expect(roadMarksText(await store.load()), contains('| pretty | D 129 · Aulnay | 46.00000,'));
    await store.remove(b);
    expect((await store.load()).single.pretty, isTrue);
  });

  test('the road followed the longest gives its number, IGN the town', () {
    expect(
        OfflineRouter.longestRoadName({
          'edges': [
            {'names': ['Rue du Four'], 'length': 0.3},
            {'length': 0.9},
            {'names': ['Route de Saintes', 'D129'], 'length': 0.2},
            {'names': ['D 129'], 'length': 0.4},
          ],
        }),
        'D 129');
    expect(OfflineRouter.longestRoadName({'edges': []}), isNull);
    expect(
        parseIgnTown({
          'features': [
            {'properties': {'city': 'Aulnay', 'postcode': '17470'}},
          ],
        }),
        'Aulnay');
    expect(parseIgnTown({'features': []}), isNull);
  });

  testWidgets('the list names the places not known yet and keeps them', (tester) async {
    final store = RoadMarkStore();
    await store.add(RoadMark(time: DateTime(2026, 12, 27, 14, 5), pretty: true, road: [north(0), north(100)]));
    var asked = 0;
    Future<void> open() => tester.pumpWidget(MaterialApp(
          home: RoadMarksScreen(
            key: UniqueKey(),
            store: store,
            locate: (_) async {
              asked++;
              return (road: 'D 129', town: 'Aulnay');
            },
          ),
        ));
    await open();
    await tester.pumpAndSettle();
    expect(find.text('D 129 · Aulnay'), findsOneWidget);
    await open();
    await tester.pumpAndSettle();
    expect(asked, 1);
  });

  Future<RoadMarkStore> pump(WidgetTester tester, List<LatLon>? Function() stretch) async {
    final store = RoadMarkStore();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: RoadMarkButton(store: store, stretch: stretch))),
    ));
    return store;
  }

  testWidgets('one tap, then the choice; the road is the one at the first tap', (tester) async {
    var road = [north(0), north(100)];
    final store = await pump(tester, () => road);
    expect(find.text('Jolie'), findsNothing);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    road = [north(900), north(1000)];
    await tester.tap(find.text('Moche'));
    await tester.pumpAndSettle();
    final mark = (await store.load()).single;
    expect(mark.pretty, isFalse);
    expect(mark.road.first.lat, north(0).lat);
    await tester.tap(find.text('Moche · annuler')); // double tap
    await tester.pump();
    expect(await store.load(), hasLength(1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    await tester.tap(find.text('Moche · annuler'));
    await tester.pumpAndSettle();
    expect(await store.load(), isEmpty);
    expect(find.byType(FloatingActionButton), findsOneWidget);
  });

  testWidgets('no answer closes the choice and saves nothing', (tester) async {
    final store = await pump(tester, () => [north(0), north(100)]);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(find.text('Jolie'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    expect(find.text('Jolie'), findsNothing);
    expect(await store.load(), isEmpty);
  });

  testWidgets('the cross closes the choice and saves nothing', (tester) async {
    final store = await pump(tester, () => [north(0), north(100)]);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('Jolie'), findsNothing);
    expect(find.byIcon(Icons.thumbs_up_down), findsOneWidget);
    expect(await store.load(), isEmpty);
  });

  test('marks changed at the same time are all kept', () async {
    SharedPreferences.setMockInitialValues({});
    final store = RoadMarkStore();
    RoadMark mark(int minute) => RoadMark(
        time: DateTime(2026, 12, 24, 10, minute), pretty: true, road: const [LatLon(46, 0), LatLon(46, 0.01)]);
    await store.add(mark(1));
    await Future.wait([
      store.add(mark(2)),
      store.update(mark(1).located(town: 'Aulnay')),
      store.add(mark(3)),
      store.remove(mark(2)),
    ]);
    final left = await store.load();
    expect(left.map((m) => m.time.minute), [3, 1]);
    expect(left.last.town, 'Aulnay');
  });
}
