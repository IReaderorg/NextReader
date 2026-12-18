import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/server_session.dart';
import '../domain/voices.dart';
import '../domain/speech_feed.dart';

final class PlatformSpeech implements SpeechRepository, VoiceRepository {
  PlatformSpeech({this.servers});
  final ServerSession? servers;
  Future<Object?> _synthesis(MethodCall call) async {
    switch (call.method) {
      case 'synthesize':
        return servers!.request(call.arguments);
      case 'cancelSynthesis':
        servers!.cancel(call.arguments);
      case 'releaseSynthesis':
        servers!.release(call.arguments);
      default:
        throw MissingPluginException();
    }
    return null;
  }

  static const _channel = MethodChannel('dev.nextreader.app/speech');
  static const _events = EventChannel('dev.nextreader.app/speech/state');
  final feed = SpeechFeed(_events.receiveBroadcastStream().map(decode));

  @override
  Stream<SpeechState> get changes => feed.changes;

  Map<String, Object> _chapter(Narration chapter) => {
    'id': chapter.id,
    'title': chapter.title,
    'text': chapter.text,
    if (!chapter.remember)
      'remember': false
    else if (chapter.bookId case final id?)
      'book': sha256
          .convert(utf8.encode('nextreader:speech:v1:$id'))
          .toString(),
  };

  @override
  Future<void> play(Narration chapter, {int? offset}) async {
    if (chapter.server != null && servers == null) {
      throw const FormatException('Missing speech provider');
    }
    final renderer = servers?.start(chapter);
    try {
      if (renderer != null) _channel.setMethodCallHandler(_synthesis);
      await _channel.invokeMethod<void>('start', {
        ..._chapter(chapter),
        'offset': ?offset,
        'renderer': ?renderer,
      });
    } on Exception {
      if (renderer != null) servers!.release({'renderer': renderer});
      rethrow;
    }
  }

  @override
  Future<bool> seekTo(String id, int offset) async =>
      await _channel.invokeMethod<bool>('seekTo', {
        'id': id,
        'offset': offset,
      }) ??
      false;

  @override
  Future<void> enqueue(String afterId, Narration? chapter) {
    servers?.stage(afterId, chapter);
    return _channel.invokeMethod<void>('enqueue', {
      'afterId': afterId,
      if (chapter != null) ..._chapter(chapter),
    });
  }

  @override
  Future<bool> switchChapter(String afterId, Narration chapter) async {
    final settle = servers?.replace(afterId, chapter);
    var accepted = false;
    try {
      accepted =
          await _channel.invokeMethod<bool>('switchChapter', {
            'afterId': afterId,
            ..._chapter(chapter),
          }) ??
          false;
      return accepted;
    } finally {
      settle?.call(accepted);
    }
  }

  @override
  Future<void> command(SpeechAction action) {
    if (action == SpeechAction.stop) servers?.clear();
    return _channel.invokeMethod<void>(action.name);
  }

  @override
  Future<void> configure({
    double? rate,
    double? pitch,
    String? voice,
    int? minutes,
  }) => _channel.invokeMethod<void>('configure', {
    'rate': ?rate,
    'pitch': ?pitch,
    'voice': ?voice,
    'minutes': ?minutes,
  });

  @override
  Future<VoiceCatalog> voiceCatalog(String engine) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'voiceCatalog',
      {'engine': engine},
    );
    if (raw == null) throw const FormatException('Missing voice catalog');
    final engines = _labels(raw['engines']);
    final selected = raw['engine'];
    final data = raw['voices'];
    final voices = <DeviceVoice>[];
    if (data is List) {
      for (final v in data) {
        if (v
            case {
              'id': final String id,
              'tag': final String tag,
              'language': final String language,
              'online': final bool online,
              'installed': final bool installed,
            }
            when id.isNotEmpty && tag.isNotEmpty) {
          voices.add(
            DeviceVoice(
              id: id,
              name: v['name'] is String ? v['name'] as String : null,
              language: language,
              tag: tag,
              online: online,
              installed: installed,
            ),
          );
        }
      }
    }
    voices.sort(
      (a, b) => a.language == b.language
          ? a.label.compareTo(b.label)
          : a.language.compareTo(b.language),
    );
    return VoiceCatalog(
      engines: engines,
      engine: selected is String && engines.containsKey(selected)
          ? selected
          : '',
      voices: voices,
      canInstall: raw['canInstall'] == true,
    );
  }

  @override
  Future<void> chooseVoice(String engine, DeviceVoice voice) =>
      _channel.invokeMethod<void>('configure', {
        'engine': engine,
        'voice': voice.id,
        'online': voice.online,
      });

  @override
  Future<void> installVoices(String engine) =>
      _channel.invokeMethod<void>('installVoices', {'engine': engine});

  static Map<String, String> _labels(Object? raw) {
    final labels = <String, String>{};
    if (raw is Map<Object?, Object?>) {
      for (final entry in raw.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String) labels[key] = value;
      }
    }
    return labels;
  }

  static SpeechState decode(Object? event) {
    if (event is! Map<Object?, Object?>) {
      return const SpeechState(phase: SpeechPhase.failed);
    }
    final voices = _labels(event['voices']);
    final remaining = event['remainingMs'];
    return SpeechState(
      phase: SpeechPhase.values.firstWhere(
        (it) => it.name == event['phase'],
        orElse: () => SpeechPhase.failed,
      ),
      offset: event['offset'] as int?,
      sleepDeadline: remaining is int && remaining > 0 && remaining <= 7200000
          ? DateTime.now().add(Duration(milliseconds: remaining))
          : null,
      chapterId: event['id'] as String?,
      title: event['title'] as String? ?? '',
      progress: ((event['progress'] as num?) ?? 0).clamp(0, 1).toDouble(),
      pitch: ((event['pitch'] as num?) ?? 1).clamp(.5, 2).toDouble(),
      canPrevious: event['canPrevious'] == true,
      canNext: event['canNext'] == true,
      hasPosition: event['hasPosition'] == true,
      rate: ((event['rate'] as num?) ?? 1).clamp(.5, 2).toDouble(),
      engine: event['engine'] as String? ?? '',
      online: event['online'] == true,
      voice: event['voice'] as String? ?? '',
      voices: voices,
      minutes: (event['minutes'] as int?) ?? 0,
      error: event['error'] as String?,
    );
  }
}
