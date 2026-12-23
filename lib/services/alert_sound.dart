import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// The alert beep, mixed with the driver's music.
///
/// The music is lowered (ducked) during the beep only. audioplayers leaves
/// the iOS audio session active after a short sound, which kept the music
/// lowered for minutes and then brought it back at full volume at once.
/// After each beep the session is released explicitly (native channel in
/// AppDelegate.swift), so the music comes back right after the beep.
class AlertSound {
  static const _channel = MethodChannel('gps_lzrs/audio_session');

  /// Pause after the end of the beep before giving the volume back.
  static const releaseDelay = Duration(milliseconds: 400);

  /// Longest beep; past it the session is released even if audioplayers
  /// never reported the end of the sound.
  static const maxBeep = Duration(seconds: 2);

  final AudioPlayer _player;
  final Future<void> Function() _release;
  StreamSubscription<void>? _done;
  Timer? _releaseTimer;

  AlertSound({AudioPlayer? player, Future<void> Function()? release})
      : _player = player ?? AudioPlayer(),
        _release = release ?? _releaseSession;

  static Future<void> _releaseSession() async {
    try {
      await _channel.invokeMethod<bool>('release');
    } on MissingPluginException {
      // web preview, tests: nothing to release
    } on PlatformException {
      // the session is busy (e.g. a phone call): iOS handles it
    }
  }

  void init() {
    _player.setAudioContext(AudioContext(
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: const {AVAudioSessionOptions.mixWithOthers, AVAudioSessionOptions.duckOthers},
      ),
    ));
    _player.setReleaseMode(ReleaseMode.stop);
    _done = _player.onPlayerComplete.listen((_) => scheduleRelease(releaseDelay));
  }

  /// Plays the beep; [onError] runs when it cannot be played.
  Future<void> play({void Function()? onError}) async {
    _releaseTimer?.cancel();
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/beep.wav'));
    } catch (_) {
      onError?.call();
    }
    // Safety net when the completion event is lost.
    scheduleRelease(maxBeep);
  }

  /// Gives the audio back to the other apps in [after], unless another beep
  /// starts meanwhile.
  void scheduleRelease(Duration after) {
    _releaseTimer?.cancel();
    _releaseTimer = Timer(after, () => _release());
  }

  void dispose() {
    _releaseTimer?.cancel();
    _done?.cancel();
    _player.dispose();
  }
}
