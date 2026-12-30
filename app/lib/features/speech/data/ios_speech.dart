import 'dart:async';

import 'package:flutter/services.dart';

import '../domain/server_session.dart';
import '../domain/speech.dart';
import '../domain/voices.dart';
import 'server_synthesis.dart';
import 'web_server_playback.dart';
import 'web_speech_controller.dart';
import 'web_speech_voices.dart';

/// Use the existing passage cursor, queue, sleep timer and Rust-approved audio
/// pipeline. The Apple driver sees only the active utterance or verified WAV.
WebSpeechController iosSpeech(
  ServerSession servers, {
  int Function(bool remote)? mergeLimit,
}) {
  final driver = _AppleOutput();
  final controller = WebSpeechController(
    driver,
    engineId: 'ios',
    engineName: 'iOS',
    mergeLimit: mergeLimit,
    server: WebServerPlayback(servers, driver, speechPassageEnds),
    onState: driver.publish,
  );
  driver._command = controller.command;
  return controller;
}

final class _AppleOutput implements WebSpeechDriver, WebAudioOutput {
  _AppleOutput() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'started' && call.arguments == _token) {
        _started?.call();
        return;
      }
      if (call.method != 'command') throw MissingPluginException();
      final action = switch (call.arguments) {
        'pause' => SpeechAction.pause,
        'play' => SpeechAction.resume,
        'stop' => SpeechAction.stop,
        'previous' => SpeechAction.previous,
        'next' => SpeechAction.next,
        _ => null,
      };
      if (action != null) await _command(action);
    });
  }

  static const _channel = MethodChannel('dev.omnira.app/ios_speech');
  late final Future<void> Function(SpeechAction) _command;
  int _token = 0;
  void Function()? _started;

  @override
  bool get isSupported => true;

  @override
  Future<WebSpeechVoices> listVoices() async {
    final voices = await _channel.invokeListMethod<Object?>('voices');
    return WebSpeechVoices([
      for (final voice in voices ?? const [])
        if (voice case {
          'identifier': final String id,
          'label': final String name,
          'language': final String language,
        })
          WebVoiceInfo(
            uri: id,
            name: name,
            tag: language,
            localService: true,
            preferred: voice['preferred'] == true,
          ),
    ]);
  }

  Future<void> _request(
    Map<String, Object> args,
    void Function() onStart,
  ) async {
    final token = ++_token;
    _started = onStart;
    try {
      final ok = await _channel.invokeMethod<bool>('play', {
        'token': token,
        ...args,
      });
      if (token == _token && ok != true) throw const FormatException();
    } finally {
      if (token == _token) _started = null;
    }
  }

  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    required DeviceVoice voice,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  }) {
    if (!voice.id.startsWith('uri:') || !voice.installed || voice.online) {
      onError(webVoiceUnavailable);
      return;
    }
    final request = _request({
      'text': text,
      'rate': rate,
      'pitch': pitch,
      'voice': voice.id.substring(4),
      'language': voice.tag,
    }, onStart);
    final token = _token;
    unawaited(
      request.then<void>(
        (_) {
          if (token == _token) onEnd();
        },
        onError: (Object _) {
          if (token == _token) onError('speech.unavailable');
        },
      ),
    );
  }

  @override
  Future<void> prepare() => _channel.invokeMethod<void>('prepare');

  @override
  Future<void> play(
    Uint8List audio, {
    required double rate,
    required void Function() onStart,
  }) => _request({'audio': audio, 'rate': rate}, onStart);

  Future<void> _send(String method, [Object? payload]) async {
    try {
      await _channel.invokeMethod<void>(method, payload);
    } on PlatformException {
      // A closing audio session may no longer own remote controls.
    } on MissingPluginException {
      // The engine has been disconnected.
    }
  }

  void publish(SpeechState state) {
    unawaited(
      _send('state', {
        'phase': state.phase.name,
        'next': state.canNext,
        'previous': state.canPrevious,
      }),
    );
  }

  @override
  void cancel() => stop();

  @override
  void stop() {
    _token++;
    _started = null;
    unawaited(_send('cancel'));
  }

  @override
  Future<void> dispose() async {
    stop();
    _channel.setMethodCallHandler(null);
  }
}
