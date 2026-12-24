import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Raw access to the on-device Valhalla engine (iOS only).
///
/// Requests and responses are Valhalla's own JSON
/// (https://valhalla.github.io/valhalla/api/turn-by-turn/api-reference/).
class ValhallaRouter {
  static const _channel = MethodChannel('gps_lzrs/valhalla');

  bool? _available;

  /// Opens the tiles bundled with the app. False when this build has no
  /// tiles or the platform is not supported; the result is cached.
  Future<bool> open() async {
    final known = _available;
    if (known != null) return known;
    if (!Platform.isIOS) return _available = false;
    try {
      return _available = await _channel.invokeMethod<bool>('open') ?? false;
    } on PlatformException {
      return _available = false;
    } on MissingPluginException {
      return _available = false;
    }
  }

  /// Valhalla `route` action. Throws [PlatformException] when Valhalla
  /// rejects the request (for example a point outside the installed region).
  Future<Map<String, dynamic>> route(Map<String, dynamic> request) =>
      _call('route', request);

  /// Valhalla `trace_attributes` action. Throws like [route].
  Future<Map<String, dynamic>> traceAttributes(Map<String, dynamic> request) =>
      _call('traceAttributes', request);

  Future<void> close() async {
    _available = null;
    await _channel.invokeMethod<void>('close');
  }

  Future<Map<String, dynamic>> _call(String method, Map<String, dynamic> request) async {
    final raw = await _channel.invokeMethod<String>(method, {'request': jsonEncode(request)});
    final answer = jsonDecode(raw!) as Map<String, dynamic>;
    // The engine does not fail: it answers an error document, whose keys
    // depend on where the error comes from (Valhalla or its iOS wrapper).
    if (answer['trip'] == null && answer['edges'] == null) {
      throw PlatformException(code: 'valhalla', message: '${answer['error'] ?? answer['message'] ?? 'no answer'}');
    }
    return answer;
  }
}
