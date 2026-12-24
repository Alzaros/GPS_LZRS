import 'dart:async';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../i18n.dart';

/// Text of [error] that can be shown on screen.
///
/// A network failure prints the whole address of the request, which holds the
/// user's TomTom key and the start and destination of the trip: one
/// screenshot would give them away. Always go through here.
String safeError(Object error) {
  if (error is TimeoutException) {
    return tr('Pas de réponse du serveur.', 'The server did not answer.');
  }
  // With an address, the request never got an answer. Without one, it is our
  // own "HTTP 403" kind of message.
  if (error is http.ClientException) {
    return error.uri == null ? redactKey(error.message) : tr('Pas de connexion.', 'No connection.');
  }
  return redactKey('$error');
}

/// [text] without any TomTom key, for logs.
String redactKey(String text) {
  final out = text.replaceAll(RegExp(r'(?<=[?&]key=)[^&\s]+'), '***');
  final key = Config.tomtomKey;
  return key.isEmpty ? out : out.replaceAll(key, '***');
}
