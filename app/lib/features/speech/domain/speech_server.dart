import 'dart:async';
import 'dart:typed_data';

enum ServerKind { coqui, gradio, piper, openai }

enum SpeechCatalog {
  voices('/api/voices'),
  kokoro('/v1/audio/voices'),
  models('/v1/models');

  const SpeechCatalog(this.path);
  final String path;
}

abstract interface class SpeechDiscovery {
  Future<SpeechServer> validate(SpeechServer server);
  Future<List<String>> discover(
    SpeechServer server,
    SpeechCatalog catalog, {
    required bool useKey,
  });
  void cancel();
}

abstract interface class SpeechKeys {
  bool supports(SpeechServer server);
  Future<bool> has(SpeechServer server);
  Future<void> replace(SpeechServer server, String? secret);
}

/// A draft or a canonical server returned by the engine. Choosing a server
/// does not authorize any text to leave the device.
final class SpeechServer {
  const SpeechServer({
    required this.kind,
    required this.address,
    this.speaker = '',
    this.language = '',
    this.model = '',
    this.speed = 1.0,
    this.apiName = '',
    this.parameters = '["{text}"]',
    this.outputIndex = 0,
    this.legacy = false,
    this.offline = false,
  });

  final ServerKind kind;
  final String address, speaker, language, model, apiName, parameters;
  final double speed;
  final int outputIndex;
  final bool legacy;
  // Session-only. Never save this choice in an engine profile.
  final bool offline;

  SpeechServer withOffline(bool enabled) => SpeechServer(
    kind: kind,
    address: address,
    speaker: speaker,
    language: language,
    model: model,
    speed: speed,
    apiName: apiName,
    parameters: parameters,
    outputIndex: outputIndex,
    legacy: legacy,
    offline: enabled,
  );
}

/// Metadata for explicit, library-wide speech cache removal. The engine
/// owns file identity checks. No passage text or paths leave the cache.
typedef AudioInventory = ({int bytes, int clips, String revision});

abstract interface class ReviewedAudioInventory {
  Future<AudioInventory?> inspectClips();
  Future<void> clearClips(String revision);
}

/// Modification age in full days. An older host can decline inspection, but
/// a review of a subset can never authorize clearing the complete inventory.
abstract interface class AgedAudioInventory {
  Future<AudioInventory?> inspectOlderClips(int days);
  Future<void> clearOlderClips(int days, String revision);
}

/// A clip already being synthesized may finish. Before requesting the next
/// clip, wait for resume or release the job immediately on cancellation.
final class SpeechDownloadControl {
  Completer<void>? _waiting;
  bool _cancelled = false;

  bool get paused => _waiting != null;
  bool get cancelled => _cancelled;

  bool pause() {
    if (paused || _cancelled) return false;
    _waiting = Completer<void>();
    return true;
  }

  bool resume() {
    if (!paused || _cancelled) return false;
    _waiting!.complete();
    _waiting = null;
    return true;
  }

  void cancel() {
    _cancelled = true;
    _waiting?.complete();
    _waiting = null;
  }

  Future<void> checkpoint() async {
    while (paused) {
      await _waiting!.future;
    }
    if (_cancelled) {
      throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
    }
  }
}

abstract interface class SpeechCache {
  Future<int> size({bool clear = false});
  Future<void> download(
    SpeechServer server,
    String text,
    void Function(int completed, int total) progress, {
    SpeechDownloadControl? control,
  });
  void cancel();
}

/// Local coverage for the same text, platform and voice used for narration.
/// Repeated clips count once per playback position, but occupy storage once.
final class ChapterAudioCoverage {
  const ChapterAudioCoverage({
    required this.clips,
    required this.available,
    required this.bytes,
    required this.revision,
    this.downloadApproval,
  });

  final int clips, available, bytes;

  /// Exact coverage for removal. Adding a clip changes this revision.
  final String revision;

  /// A download can skip clips filled since inspection. Hosts without
  /// reviewed plans leave this absent.
  final String? downloadApproval;

  bool get complete => clips > 0 && available == clips;
}

abstract interface class ChapterSpeechCache {
  /// With no [review], only inspect local audio. Pass the inspected revision
  /// to remove the matching clips after confirmation.
  /// Older servers without inspection return null for read-only requests.
  Future<ChapterAudioCoverage?> chapter(
    SpeechServer server,
    String text, {
    String? review,
  });
}

abstract interface class ReviewedSpeechCache
    implements SpeechCache, ChapterSpeechCache {
  /// Pass the inspected approval only after the user confirms the download.
  @override
  Future<void> download(
    SpeechServer server,
    String text,
    void Function(int completed, int total) progress, {
    String? approval,
    SpeechDownloadControl? control,
  });
}

enum SpeechIssue {
  endpoint,
  identifier,
  model,
  speed,
  method,
  parameters,
  rejected,
  cancelled,
  busy,
  timeout,
  unavailable,
  tooLarge,
  badResponse,
  storage,
  stale,
  name,
}

final class SynthesisFailure implements Exception {
  const SynthesisFailure([
    this.operation = 'synthesis',
    this.cause,
    this.issue = SpeechIssue.unavailable,
  ]);

  final String operation;
  final Object? cause;
  final SpeechIssue issue;
}

abstract interface class SpeechSynthesis {
  Future<Uint8List> render(SpeechServer server, String passage);
  void cancel();
}

final class WaveMetadata {
  const WaveMetadata({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.bytes,
    required this.durationSeconds,
  });
  final int sampleRate, channels, bitsPerSample, bytes;
  final double durationSeconds;
}

/// Probes use a separate request from playback so closing Audio Studio cannot
/// interrupt an approved listening session.
abstract interface class SpeechProbe {
  Future<SpeechServer> validate(SpeechServer server);
  Future<WaveMetadata> probe(SpeechServer server, String sample);
  void cancel();
}
