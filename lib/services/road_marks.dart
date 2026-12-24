import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../geo.dart';

/// The last kilometer driven, kept in memory only: what a mark is about.
class DrivenTrail {
  /// What one tap judges: the road just driven, not the one ahead.
  static const lengthMeters = 1000.0;

  /// Points closer than this add nothing to recognise the road.
  static const stepMeters = 40.0;

  /// Longer jumps (tunnel, GPS lost) are not a road that was driven.
  static const gapMeters = 500.0;

  final List<LatLon> _points = [];

  void add(LatLon p) {
    if (_points.isNotEmpty) {
      final d = distanceMeters(_points.last, p);
      if (d < stepMeters) return;
      if (d > gapMeters) _points.clear();
    }
    _points.add(p);
    var length = cumulativeDistances(_points).last;
    while (_points.length > 2) {
      length -= distanceMeters(_points[0], _points[1]);
      if (length < lengthMeters) break;
      _points.removeAt(0);
    }
  }

  void clear() => _points.clear();

  /// Null until the car has moved.
  List<LatLon>? get stretch => _points.length < 2 ? null : List.of(_points);
}

/// A stretch of road that the driver found pretty or dull.
class RoadMark {
  final DateTime time;
  final bool pretty;

  /// The road, in the direction driven.
  final List<LatLon> road;

  /// Name of that road ("D 129") and town around it, once looked up.
  final String? roadName, town;

  const RoadMark({required this.time, required this.pretty, required this.road, this.roadName, this.town});

  RoadMark located({String? roadName, String? town}) => RoadMark(
      time: time, pretty: pretty, road: road, roadName: roadName ?? this.roadName, town: town ?? this.town);

  /// "D 129 · Aulnay", or the coordinates while neither is known.
  String get place {
    final known = [?roadName, ?town];
    if (known.isNotEmpty) return known.join(' · ');
    final p = road[road.length ~/ 2];
    return '${p.lat.toStringAsFixed(4)}, ${p.lon.toStringAsFixed(4)}';
  }

  Map<String, dynamic> toJson() => {
        'time': time.millisecondsSinceEpoch,
        'pretty': pretty,
        'roadName': ?roadName,
        'town': ?town,
        'road': [
          for (final p in road) [p.lat, p.lon],
        ],
      };

  factory RoadMark.fromJson(Map<String, dynamic> j) => RoadMark(
        time: DateTime.fromMillisecondsSinceEpoch(j['time'] as int),
        pretty: j['pretty'] as bool,
        roadName: j['roadName'] as String?,
        town: j['town'] as String?,
        road: [
          for (final p in j['road'] as List) LatLon(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble()),
        ],
      );
}

/// Marks kept on the phone, newest first. They only leave it when the driver
/// sends them.
class RoadMarkStore {
  static const _key = 'road_marks_v1';
  static const maxMarks = 500;

  Future<List<RoadMark>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      return [for (final e in jsonDecode(raw) as List) RoadMark.fromJson(e as Map<String, dynamic>)];
    } catch (_) {
      return []; // written by another version of the app
    }
  }

  Future<void> _save(List<RoadMark> marks) async => (await SharedPreferences.getInstance())
      .setString(_key, jsonEncode([for (final m in marks.take(maxMarks)) m.toJson()]));

  /// One change at a time: a place found while a mark is made or deleted must
  /// not lose the first or bring back the second.
  Future<void> _last = Future.value();
  Future<void> _change(List<RoadMark> Function(List<RoadMark>) edit) =>
      _last = _last.catchError((_) {}).then((_) async => _save(edit(await load())));

  Future<void> add(RoadMark mark) => _change((marks) => [mark, ...marks]);

  Future<void> remove(RoadMark mark) => _change((marks) =>
      [...marks]..removeWhere((m) => m.time.millisecondsSinceEpoch == mark.time.millisecondsSinceEpoch));

  /// Replaces the mark made at the same time, if it is still there.
  Future<void> update(RoadMark mark) => _change((marks) => [
        for (final m in marks)
          m.time.millisecondsSinceEpoch == mark.time.millisecondsSinceEpoch ? mark : m,
      ]);

  Future<void> clear() => _change((_) => const []);
}

/// The marks as plain text, one per line, oldest first: it can be pasted in a
/// conversation as well as saved as a file.
String roadMarksText(List<RoadMark> marks) => [
      'GPS LZRS road marks v2: time | pretty or dull | place | lat,lon ...',
      for (final m in marks.reversed)
        [
          m.time.toIso8601String().substring(0, 16),
          m.pretty ? 'pretty' : 'dull',
          m.place,
          [for (final p in m.road) '${p.lat.toStringAsFixed(5)},${p.lon.toStringAsFixed(5)}'].join(' '),
        ].join(' | '),
    ].join('\n');
