import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/server_session.dart';
import '../domain/voices.dart';
import '../domain/speech_feed.dart';
import 'speech_backend_interface.dart';
import 'speech_bridge.dart';

final class PlatformSpeech
    implements
        SpeechBackend,
        OlderListeningPositions,
        BookListeningPositions,
        LocalSpeechQueue,
        SpeechUiLifecycle,
        VoiceAudition {
  PlatformSpeech({this.servers, this.mergeLimit});
  final int Function(bool remote)? mergeLimit;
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

  static const _channel = MethodChannel('dev.omnira.app/speech');
  static const _events = EventChannel('dev.omnira.app/speech/state');
  @override
  final feed = SpeechFeed(_events.receiveBroadcastStream().map(decode));

  @override
  Stream<SpeechState> get changes => feed.changes;

  @override
  SpeechState? get latestSpeech => feed.latest;

  @override
  Future<bool> enqueueLocal(String afterId, Narration? chapter) async {
    final current = feed.latest;
    if (chapter != null &&
        (!chapter.translated ||
            !chapter.scoped ||
            chapter.server != null ||
            servers?.active != null ||
            current?.chapterId != afterId ||
            current?.phase != SpeechPhase.speaking ||
            current?.online != false)) {
      return false;
    }
    // Never call servers.stage for a local successor, even on an older host.
    try {
      return await _channel.invokeMethod<bool>('enqueueLocal', {
            'afterId': afterId,
            if (chapter != null) ..._chapter(chapter),
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  // Private channel keys, independent of the isolate and of the renderer.
  // Keep the existing per-book encoding for explicit recovery and old callers.
  String _scope(String value) =>
      sha256.convert(utf8.encode('omnira:speech:$value')).toString();

  Map<String, Object> _chapter(Narration chapter, {bool includeMedia = true}) =>
      {
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
        if (!chapter.remember)
          'remember': false
        else ...{
          if (includeMedia) ...{
            if (chapter.bookTitle case final name? when name.isNotEmpty)
              'bookTitle': name,
            if (chapter.chapterTitle case final name? when name.isNotEmpty)
              'chapterTitle': name,
            if (chapter.cover case final bytes? when bytes.isNotEmpty)
              'cover': bytes,
            if (chapter.bookId case final id?) ...{
              'bookId': id,
              'chapterIndex': ?chapter.chapterIndex,
            },
          },
          if (chapter.bookId case final id?) ...{
            'book': _scope('v1:$id'),
            if (chapter.chapterIndex case final index?)
              'slot': _scope('v3:$id:$index:${chapter.title}'),
          },
        },
      };

  @override
  Future<bool> hasBookPosition(Narration chapter) async {
    if (!chapter.scoped || chapter.server != null || servers?.active != null) {
      return true;
    }
    try {
      return await _channel.invokeMethod<bool>('hasBookPosition', {
            'book': _scope('v1:${chapter.bookId}'),
          }) !=
          false;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  @override
  Future<bool> hasPreviousPosition(Narration chapter) async {
    if (!chapter.scoped) return false;
    return await _channel.invokeMethod<bool>('hasPreviousPosition', {
          'book': _scope('v1:${chapter.bookId}'),
        }) ==
        true;
  }

  @override
  Future<OlderListeningPosition?> previousPosition(Narration chapter) async {
    if (!chapter.scoped) return null;
    final offset = await _channel.invokeMethod<int>(
      'previousPosition',
      _chapter(chapter, includeMedia: false),
    );
    if (offset == null || offset <= 0 || offset >= chapter.text.length) {
      return null;
    }
    final matches = await speechCall('previousPosition', () async {
      return api.speechLegacyMatches(
        db: await EngineDatabase().path,
        bookId: chapter.bookId!,
        index: chapter.chapterIndex!,
        title: chapter.title,
      );
    });
    return switch (matches) {
      1 => (offset: offset, ambiguous: false),
      2 => (offset: offset, ambiguous: true),
      _ => null,
    };
  }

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
        if (mergeLimit case final limit?)
          'mergeLimit': chapter.server?.offline == true
              ? 0
              : limit(renderer != null),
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
  Future<bool> previewVoice({
    required String requestId,
    required String engine,
    required DeviceVoice voice,
    required String text,
  }) async {
    if (!voice.installed || text.trim().isEmpty || text.length > 500) {
      throw const FormatException('speech.voice');
    }
    final result = await _channel.invokeMethod<bool>('previewVoice', {
      'requestId': requestId,
      'engine': engine,
      'voice': voice.id,
      'tag': voice.tag,
      'online': voice.online,
      'text': text,
    });
    if (result == null) throw const FormatException('speech.voice');
    return result;
  }

  @override
  Future<void> cancelVoicePreview(String requestId) => _channel
      .invokeMethod<void>('cancelVoicePreview', {'requestId': requestId});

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

  bool? _uiActive;

  @override
  void setUiActive(bool active) {
    if (_uiActive == active) return;
    _uiActive = active;
    unawaited(
      _channel
          .invokeMethod<void>('setUiActive', {'active': active})
          .catchError((Object _) {}),
    );
  }

  static final _phaseByName = SpeechPhase.values.asNameMap();
  static Map<String, String> _lastVoices = const {};

  static Map<String, String> _cachedVoices(Object? raw) {
    if (raw is! Map<Object?, Object?> || raw.isEmpty) return const {};
    if (raw.length == _lastVoices.length) {
      var same = true;
      for (final entry in raw.entries) {
        if (entry.key is! String ||
            entry.value is! String ||
            _lastVoices[entry.key] != entry.value) {
          same = false;
          break;
        }
      }
      if (same) return _lastVoices;
    }
    return _lastVoices = _labels(raw);
  }

  static SpeechState decode(Object? event) {
    if (event is! Map<Object?, Object?>) {
      return const SpeechState(phase: SpeechPhase.failed);
    }
    final voices = _cachedVoices(event['voices']);
    final remaining = event['remainingMs'];
    final phaseName = event['phase'];
    return SpeechState(
      phase: phaseName is String
          ? (_phaseByName[phaseName] ?? SpeechPhase.failed)
          : SpeechPhase.failed,
      offset: event['offset'] as int?,
      mergedEnd: switch (event['mergedEnd']) {
        final int end when end > 0 => end,
        _ => null,
      },
      sleepDeadline: remaining is int && remaining > 0 && remaining <= 7200000
          ? DateTime.now().add(Duration(milliseconds: remaining))
          : null,
      chapterId: event['id'] as String?,
      title: event['title'] as String? ?? '',
      progress: ((event['progress'] as num?) ?? 0).clamp(0, 1).toDouble(),
      pitch: ((event['pitch'] as num?) ?? 1).clamp(.5, 2).toDouble(),
      canPrevious: event['canPrevious'] == true,
      resumeOnFocus:
          event['phase'] == 'paused' && event['resumeOnFocus'] == true,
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
