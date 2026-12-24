import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

import '../i18n.dart';

/// iPhone notification "your trip was cut".
///
/// An app that iOS has closed cannot say anything, so the notification is
/// scheduled in advance and pushed back as long as the app is alive: iOS
/// shows it by itself once the app has been silent for [silence].
class TripWatch {
  static const _channel = MethodChannel('gps_lzrs/trip_watch');

  static const silence = Duration(minutes: 2);

  /// How often to call [keepAlive]; well under [silence].
  static const every = Duration(seconds: 30);

  /// Asks for the notification permission the first time.
  Future<void> keepAlive(String destination) => _call('arm', {
        'title': tr('Trajet interrompu', 'Trip interrupted'),
        'body': tr('Reprendre vers $destination ?', 'Resume to $destination?'),
        'seconds': silence.inSeconds,
      });

  /// No trip any more: nothing to announce, and removes what was shown.
  Future<void> stop() => _call('disarm');

  Future<void> _call(String method, [Map<String, Object>? args]) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (_) {
      // The trip goes on without the notification.
    }
  }
}
