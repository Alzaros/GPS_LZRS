import 'dart:io' show File;

import 'package:maplibre_gl/maplibre_gl.dart';

import '../demo.dart';
import 'offline_download.dart';

/// Space taken by the maps kept on the phone. [bytes] is the whole map file:
/// the saved maps, plus up to 50 MB of places looked at recently, which
/// MapLibre trims by itself.
typedef OfflineUsage = ({int maps, int bytes});

/// The maps saved on the phone, and when they are deleted.
///
/// Two kinds, told apart by their name: "auto:..." for the maps around
/// favourites ([OfflineAutoService]), anything else for a trip saved by hand.
class OfflineMaps {
  static const autoPrefix = 'auto:';
  static const _savedKey = 'saved';

  /// A trip map is deleted this long after its download (Alban's choice).
  static const keepTrips = Duration(days: 30);

  // The MapLibre calls, replaced in tests.
  Future<List<OfflineRegion>> regions() => getListOfRegions();
  Future<void> delete(int id) => deleteOfflineRegion(id);
  Future<void> setMetadata(int id, Map<String, dynamic> metadata) => updateOfflineRegionMetadata(id, metadata);
  Future<void> reset() => resetOfflineDatabase();
  Future<String?> databasePath() => getOfflineDatabasePath();

  /// Downloads a region and keeps the date with it. The same area saved again
  /// replaces its older copy (done by the MapLibre plugin).
  Future<void> download(
    OfflineRegionDefinition definition, {
    required String name,
    void Function(double percent)? onProgress,
  }) async {
    await setOfflineTileCountLimit(100000);
    await downloadWholeRegion(
      definition,
      name: name,
      metadata: {_savedKey: DateTime.now().toIso8601String()},
      onProgress: onProgress,
    );
  }

  static String nameOf(OfflineRegion r) => '${r.metadata['name'] ?? ''}';

  static bool isAuto(OfflineRegion r) => nameOf(r).startsWith(autoPrefix);

  /// Deletes the trip maps older than [keepTrips]. Maps saved before the app
  /// kept the date get today's.
  Future<void> deleteOldTrips({DateTime? now}) async {
    final today = now ?? DateTime.now();
    for (final r in await regions()) {
      if (isAuto(r)) continue;
      final saved = DateTime.tryParse('${r.metadata[_savedKey]}');
      if (saved == null) {
        await _tryTo(() => setMetadata(r.id, {...r.metadata, _savedKey: today.toIso8601String()}));
      } else if (today.difference(saved) >= keepTrips) {
        await _tryTo(() => delete(r.id));
      }
    }
  }

  /// Deletes the favourite maps whose key (name without [autoPrefix]) is
  /// [unwanted].
  Future<void> deleteAuto(bool Function(String key) unwanted) async {
    for (final r in await regions()) {
      if (isAuto(r) && unwanted(nameOf(r).substring(autoPrefix.length))) {
        await _tryTo(() => delete(r.id));
      }
    }
  }

  /// One map that cannot be deleted must not keep the others: next time.
  static Future<void> _tryTo(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {}
  }

  Future<OfflineUsage> usage() async {
    if (Demo.enabled) return _demoUsage;
    final maps = (await regions()).length;
    final path = await databasePath();
    var bytes = 0;
    if (path != null) {
      for (final suffix in const ['', '-wal', '-shm']) {
        final file = File('$path$suffix');
        if (await file.exists()) bytes += await file.length();
      }
    }
    return (maps: maps, bytes: bytes);
  }

  /// Deletes every map, saved or only looked at.
  Future<void> clear() async {
    if (Demo.enabled) {
      _demoUsage = (maps: 0, bytes: 0);
      return;
    }
    await reset();
  }

  static OfflineUsage _demoUsage = (maps: 4, bytes: 312000000);
}
