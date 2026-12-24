import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/geo.dart';
import 'package:gps_lzrs/services/geocoding.dart';
import 'package:gps_lzrs/services/routing.dart';
import 'package:gps_lzrs/services/tolls.dart';
import 'package:gps_lzrs/services/trip_store.dart';
import 'package:gps_lzrs/services/trip_watch.dart';
import 'package:shared_preferences/shared_preferences.dart';

final now = DateTime(2026, 12, 24, 15);
const station = TollStation(12, 'Pons', 'exit', LatLon(45.58, -0.55));

SavedTrip trip({Duration silentFor = const Duration(minutes: 5)}) => SavedTrip(
      destination: const Place('Niort', '79000 Niort', LatLon(46.3237, -0.4588)),
      mode: RouteMode.chill,
      avoids: const {RouteMode.chill: RouteAvoid(tolls: true, ferries: true)},
      startedAt: now.subtract(const Duration(hours: 1)),
      lastSeen: now.subtract(silentFor),
      plannedSeconds: 7200,
      latestArrival: now.add(const Duration(hours: 2)),
      tollPlan: const TollPlan(12, 8.5, [station], [15000], station, station),
      tollAlerted: const {12},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a trip cut short comes back with its options', () async {
    final store = TripStore();
    expect(await store.interrupted(now), isNull);
    await store.save(trip());
    final back = (await store.interrupted(now))!;
    expect(back.destination.name, 'Niort');
    expect(back.destination.position.lat, 46.3237);
    expect(back.mode, RouteMode.chill);
    expect(back.avoids[RouteMode.chill], const RouteAvoid(tolls: true, ferries: true));
    expect(back.avoids[RouteMode.normal], const RouteAvoid());
    expect(back.startedAt, trip().startedAt);
    expect(back.latestArrival, trip().latestArrival);
    expect(back.plannedSeconds, 7200);
    expect(back.tollPlan!.stops.single.name, 'Pons');
    expect(back.tollPlan!.saving, 3.5);
    expect(back.tollAlerted, {12});
  });

  test('a trip saved in the former Rapide mode keeps its ticks in Normal', () {
    final json = trip().toJson();
    json['mode'] = 'fast';
    json['avoids'] = {
      'fast': {'tolls': false, 'motorways': true, 'ferries': false},
      'normal': {'tolls': false, 'motorways': false, 'ferries': false},
    };
    final back = SavedTrip.fromJson(json);
    expect(back.mode, RouteMode.normal);
    expect(back.avoids[RouteMode.normal], const RouteAvoid(motorways: true));
  });

  test('a finished trip is not offered', () async {
    final store = TripStore();
    await store.save(trip());
    await store.clear();
    expect(await store.interrupted(now), isNull);
  });

  test('an old or unreadable trip is erased', () async {
    final store = TripStore();
    await store.save(trip(silentFor: const Duration(hours: 4)));
    expect(await store.interrupted(now), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
    await prefs.setString('current_trip_v1', '{"destination":1}');
    expect(await store.interrupted(now), isNull);
    expect(prefs.getKeys(), isEmpty);
  });

  test('not offered once at the destination', () {
    expect(trip().worthResuming(now, const LatLon(45.75, -0.63)), isTrue);
    expect(trip().worthResuming(now, const LatLon(46.3240, -0.4590)), isFalse);
  });

  test('close to the destination with a stop still to come: offered', () {
    final json = trip().toJson()..['stops'] = [const Place('Saintes', '', LatLon(45.7464, -0.6334)).toJson()];
    expect(SavedTrip.fromJson(json).worthResuming(now, const LatLon(46.3240, -0.4590)), isTrue);
  });

  test('the notification is pushed back on iPhone and never breaks the trip', () async {
    const channel = MethodChannel('gps_lzrs/trip_watch');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await TripWatch().keepAlive('Niort'); // no native side: ignored
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return null;
    });
    await TripWatch().keepAlive('Niort');
    await TripWatch().stop();
    expect(calls.map((c) => c.method), ['arm', 'disarm']);
    expect(calls.first.arguments['body'], contains('Niort'));
    expect(calls.first.arguments['seconds'], greaterThan(TripWatch.every.inSeconds * 2));
  });
}
