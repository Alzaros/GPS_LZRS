import 'dart:async';

import 'package:maplibre_gl/maplibre_gl.dart';

typedef StartDownload = Future<OfflineRegion> Function(
  OfflineRegionDefinition definition, {
  Map<String, dynamic> metadata,
  Function(DownloadRegionStatus event)? onEvent,
});

/// Downloads a map region and completes once its tiles are on the phone.
///
/// [downloadOfflineRegion] itself completes as soon as the region is created,
/// before any tile: only its events tell the end. 100 % is not the end, since
/// the number of tiles is not known at the start. After [stalled] without
/// news, it is a success if everything known was there, else a failure
/// (Wi-Fi lost). [start] is for tests.
Future<void> downloadWholeRegion(
  OfflineRegionDefinition definition, {
  required String name,
  Map<String, dynamic> metadata = const {},
  void Function(double percent)? onProgress,
  Duration stalled = const Duration(minutes: 2),
  StartDownload start = downloadOfflineRegion,
}) async {
  final done = Completer<void>();
  void fail(Object e) {
    if (!done.isCompleted) done.completeError(e);
  }

  void succeed() {
    if (!done.isCompleted) done.complete();
  }

  var percent = 0.0;
  Timer? watch;
  void alive() {
    watch?.cancel();
    if (done.isCompleted) return;
    watch = Timer(stalled, () => percent >= 100 ? succeed() : fail(TimeoutException('Offline map', stalled)));
  }

  alive();
  unawaited(start(
    definition,
    metadata: {...metadata, 'name': name},
    onEvent: (e) {
      if (e is Success) {
        succeed();
      } else if (e is Error) {
        fail(e.cause);
      } else if (e is InProgress) {
        percent = e.progress;
        onProgress?.call(percent);
      }
      alive();
    },
  ).then((_) {}, onError: fail));
  try {
    await done.future;
  } finally {
    watch?.cancel();
  }
}
