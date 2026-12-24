import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

/// The user's TomTom key in the iPhone Keychain (ios/Runner/AppDelegate.swift):
/// encrypted, and left out of backups restored on another phone, unlike the
/// app preferences. Other platforms have none.
class SecureKeyStore {
  static const _channel = MethodChannel('gps_lzrs/secure_key');

  const SecureKeyStore();

  static bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// The saved key, or null when there is none or the Keychain is refused.
  Future<String?> read() async {
    if (!_supported) return null;
    try {
      return await _channel.invokeMethod<String>('read');
    } catch (_) {
      return null;
    }
  }

  /// Saves [value] (empty: erases it). False when it could not be saved.
  Future<bool> write(String value) async {
    if (!_supported) return false;
    try {
      return await _channel.invokeMethod<bool>('write', value) ?? false;
    } catch (_) {
      return false;
    }
  }
}
