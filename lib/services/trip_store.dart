import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../geo.dart';
import 'geocoding.dart';
import 'routing.dart';
import 'tolls.dart';

/// The trip under way, kept on the phone so that it can be resumed when iOS
/// has closed the app. The route itself is not kept: it is calculated again
/// from where the car is.
class SavedTrip {
  /// Older than this, the driver has most likely moved on: not offered.
  static const maxAge = Duration(hours: 3);

  /// Closer than this (m), the trip was over anyway.
  static const arrivedMeters = 300.0;

  final Place destination;

  /// Stops not reached yet, in order.
  final List<Place> stops;
  final RouteMode mode;
  final Map<RouteMode, RouteAvoid> avoids;
  final DateTime startedAt;

  /// Last time the app was known to be running.
  final DateTime lastSeen;
  final int plannedSeconds;

  /// Chill: latest arrival accepted at departure.
  final DateTime? latestArrival;

  /// Accepted toll split, and the stops already announced.
  final TollPlan? tollPlan;
  final Set<int> tollAlerted;

  const SavedTrip({
    required this.destination,
    this.stops = const [],
    required this.mode,
    required this.avoids,
    required this.startedAt,
    required this.lastSeen,
    required this.plannedSeconds,
    this.latestArrival,
    this.tollPlan,
    this.tollAlerted = const {},
  });

  /// Whether to offer it again. Close to the destination it is over, unless a
  /// stop was still to come (a round trip passes near its end). [position] is
  /// null until the first GPS fix.
  bool worthResuming(DateTime now, LatLon? position) =>
      now.difference(lastSeen) <= maxAge &&
      (position == null || stops.isNotEmpty || distanceMeters(position, destination.position) > arrivedMeters);

  Map<String, dynamic> toJson() => {
        'destination': destination.toJson(),
        'stops': [for (final s in stops) s.toJson()],
        'mode': mode.name,
        'avoids': {
          for (final MapEntry(key: m, value: a) in avoids.entries)
            m.name: {'tolls': a.tolls, 'motorways': a.motorways, 'ferries': a.ferries},
        },
        'startedAt': startedAt.millisecondsSinceEpoch,
        'lastSeen': lastSeen.millisecondsSinceEpoch,
        'plannedSeconds': plannedSeconds,
        'latestArrival': latestArrival?.millisecondsSinceEpoch,
        'tollPlan': tollPlan == null ? null : _tollToJson(tollPlan!),
        'tollAlerted': tollAlerted.toList(),
      };

  factory SavedTrip.fromJson(Map<String, dynamic> j) {
    final avoids = j['avoids'] as Map<String, dynamic>;
    // Saved by a version that still had the Rapide mode, now Normal.
    if (j['mode'] == 'fast') avoids['normal'] = avoids['fast'];
    final latest = j['latestArrival'] as int?;
    final toll = j['tollPlan'] as Map<String, dynamic>?;
    return SavedTrip(
      destination: Place.fromJson(j['destination'] as Map<String, dynamic>),
      stops: [for (final s in j['stops'] as List? ?? const []) Place.fromJson(s as Map<String, dynamic>)],
      mode: RouteMode.fromName(j['mode'] as String?),
      avoids: {
        for (final m in RouteMode.values)
          m: switch (avoids[m.name]) {
            {'tolls': final bool t, 'motorways': final bool w, 'ferries': final bool f} =>
              RouteAvoid(tolls: t, motorways: w, ferries: f),
            _ => const RouteAvoid(),
          },
      },
      startedAt: DateTime.fromMillisecondsSinceEpoch(j['startedAt'] as int),
      lastSeen: DateTime.fromMillisecondsSinceEpoch(j['lastSeen'] as int),
      plannedSeconds: j['plannedSeconds'] as int,
      latestArrival: latest == null ? null : DateTime.fromMillisecondsSinceEpoch(latest),
      tollPlan: toll == null ? null : _tollFromJson(toll),
      tollAlerted: {for (final i in j['tollAlerted'] as List) i as int},
    );
  }

  static Map<String, dynamic> _stationToJson(TollStation s) =>
      {'index': s.index, 'name': s.name, 'kind': s.kind, ...s.position.toJson()};

  static TollStation _stationFromJson(Object? j) {
    final s = j as Map<String, dynamic>;
    return TollStation(s['index'] as int, s['name'] as String, s['kind'] as String, LatLon.fromJson(s));
  }

  static Map<String, dynamic> _tollToJson(TollPlan p) => {
        'fullPrice': p.fullPrice,
        'splitPrice': p.splitPrice,
        'stops': [for (final s in p.stops) _stationToJson(s)],
        'along': p.stopAlongMeters,
        'entry': _stationToJson(p.entry),
        'exit': _stationToJson(p.exit),
      };

  // JSON written on the web turns 8.0 into 8: read numbers as num.
  static TollPlan _tollFromJson(Map<String, dynamic> j) => TollPlan(
        (j['fullPrice'] as num).toDouble(),
        (j['splitPrice'] as num).toDouble(),
        [for (final s in j['stops'] as List) _stationFromJson(s)],
        [for (final m in j['along'] as List) (m as num).toDouble()],
        _stationFromJson(j['entry']),
        _stationFromJson(j['exit']),
      );
}

/// Holds the trip from departure to arrival (or "stop"): one still there
/// when the app starts was cut short.
class TripStore {
  static const _key = 'current_trip_v1';

  Future<void> save(SavedTrip trip) async =>
      (await SharedPreferences.getInstance()).setString(_key, jsonEncode(trip.toJson()));

  Future<void> clear() async => (await SharedPreferences.getInstance()).remove(_key);

  /// The trip that was cut short, or null. One that cannot be offered any
  /// more (too old, unreadable) is erased.
  Future<SavedTrip?> interrupted(DateTime now) async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return null;
    try {
      final trip = SavedTrip.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (trip.worthResuming(now, null)) return trip;
    } catch (_) {
      // written by another version of the app
    }
    await clear();
    return null;
  }
}
