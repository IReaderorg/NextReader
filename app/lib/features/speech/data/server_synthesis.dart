import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/protected_providers.dart' as protected;
import '../../../bridge/engine.dart';
import '../../../bridge/text_results.dart';
import '../../library/domain/notebook.dart' show TextResults;
import '../../../bridge/wire.dart'
    show SpeechCacheCoverage, SpeechCacheInventory, SpeechDownloadReview;
import '../domain/server_session.dart';
import '../domain/speech_server.dart';
import 'speech_bridge.dart';
import 'speech_keys.dart';

/// Return offsets for this exact in-memory edition. No profile, saved
/// chapter or server-synthesis request is involved in this operation.
Future<TextResults> findSpokenText(
  String text,
  String query, {
  int from = 0,
  int limit = 50,
}) => speechCall('find', () async {
  await ensureEngine();
  return textResults(
    await api.speechFindText(
      text: text,
      query: query,
      fromUtf16: from,
      limit: limit,
    ),
  );
});

/// Split an oversized paragraph once. Offsets from the engine are exclusive
/// UTF-16 ends, shared by every subsequent play of that paragraph.
Future<List<int>> speechPassageEnds(String text) =>
    speechCall('passages', () async {
      await ensureEngine();
      return api.speechPassageEnds(text: text);
    });

/// One instance per listener or sample tester. Request IDs only correlate
/// cancellation. Provider requests, limits and audio checks belong to Rust.
final class ServerSynthesis
    implements
        SpeechSynthesis,
        SpeechProbe,
        ReviewedSpeechCache,
        ReviewedAudioInventory,
        AgedAudioInventory,
        SpeechDiscovery {
  String? _pending;
  String? _clipRequest;
  SpeechDownloadControl? _downloadControl;
  bool? _supportsReview;

  @override
  Future<SpeechServer> validate(SpeechServer server) =>
      speechCall('validate', () async {
        await ensureEngine();
        return decodeSpeechServer(
          await api.speechValidate(server: encodeSpeechServer(server)),
        );
      });

  @override
  Future<List<String>> discover(
    SpeechServer server,
    SpeechCatalog catalog, {
    required bool useKey,
  }) => _send('discover', (id) async {
    final destination = encodeSpeechServer(server);
    if (!useKey) {
      return api.speechDiscover(
        server: destination,
        kind: catalog.name,
        approved: true,
        requestId: id,
      );
    }
    final secret = await deviceSpeechKeys.read(server);
    if (_pending != id || secret == null) {
      throw const SynthesisFailure('discover', null, SpeechIssue.rejected);
    }
    return protected.speechDiscoverAuthenticated(
      server: destination,
      kind: catalog.name,
      approved: true,
      requestId: id,
      secret: secret,
    );
  });

  @override
  Future<Uint8List> render(SpeechServer server, String passage) =>
      server.offline
      ? _send(
          'replay',
          (id) async => api.speechCache(
            db: await EngineDatabase().path,
            server: encodeSpeechServer(server),
            passage: passage,
            action: 'replay',
            approved: false,
            requestId: id,
          ),
        )
      : _send('render', (id) async {
          final secret = await deviceSpeechKeys.read(server);
          if (_pending != id) throw const SynthesisFailure('cancelled');
          if (secret != null) {
            return protected.speechAuthenticated(
              db: await EngineDatabase().path,
              server: encodeSpeechServer(server),
              passage: passage,
              action: 'render',
              approved: true,
              requestId: id,
              secret: secret,
            );
          }
          return api.speechRender(
            server: encodeSpeechServer(server),
            passage: passage,
            approved: true,
            requestId: id,
          );
        });

  @override
  Future<AudioInventory?> inspectClips() => _inventory(null);

  @override
  Future<AudioInventory?> inspectOlderClips(int days) => _inventory(days);

  Future<AudioInventory?> _inventory(int? days) =>
      speechCall('inspectClips', () async {
        await ensureEngine();
        final db = await EngineDatabase().path;
        // Older HTTP servers can lack operations required by the native API.
        final Future<SpeechCacheInventory?> request = days == null
            ? api.speechCacheInventory(db: db)
            : api.speechAgedInventory(db: db, days: days);
        final inventory = await request;
        if (inventory == null) return null;
        if (inventory.revision.isEmpty) {
          throw const SynthesisFailure('inspectClips', null, SpeechIssue.stale);
        }
        return (
          bytes: inventory.bytes,
          clips: inventory.clips,
          revision: inventory.revision,
        );
      });

  @override
  Future<void> clearClips(String revision) =>
      speechCall('clearClips', () async {
        await ensureEngine();
        await api.speechClearInventory(
          db: await EngineDatabase().path,
          revision: revision,
        );
      });

  @override
  Future<void> clearOlderClips(int days, String revision) =>
      speechCall('clearClips', () async {
        await ensureEngine();
        await api.speechClearAgedInventory(
          db: await EngineDatabase().path,
          days: days,
          revision: revision,
        );
      });

  @override
  Future<int> size({bool clear = false}) => speechCall('cacheSize', () async {
    await ensureEngine();
    return api.speechCacheSize(db: await EngineDatabase().path, clear: clear);
  });

  @override
  Future<ChapterAudioCoverage?> chapter(
    SpeechServer server,
    String text, {
    String? review,
  }) => speechCall('chapterAudio', () async {
    await ensureEngine();
    final db = await EngineDatabase().path;
    final destination = encodeSpeechServer(server);
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    if (review == null && _supportsReview != false) {
      final Future<SpeechDownloadReview?> request = api.speechCacheReviewedPlan(
        db: db,
        server: destination,
        passage: text,
        platform: platform,
      );
      final plan = await request;
      if (plan != null) {
        _supportsReview = true;
        if (plan.approval.isEmpty ||
            plan.coverage.clips == 0 ||
            plan.coverage.revision.isEmpty) {
          throw const SynthesisFailure('cachePlan');
        }
        return _coverage(plan.coverage, approval: plan.approval);
      }
      // Only a host lacking the operation on first inspection can use the
      // legacy flow. Losing support must never broaden an approved request.
      if (_supportsReview == true) {
        throw const SynthesisFailure('cachePlan', null, SpeechIssue.stale);
      }
      _supportsReview = false;
    }
    final Future<SpeechCacheCoverage?> coverage = api.speechCacheChapter(
      db: db,
      server: destination,
      passage: text,
      platform: platform,
      review: review,
    );
    final value = await coverage;
    return value == null ? null : _coverage(value);
  });

  ChapterAudioCoverage _coverage(
    SpeechCacheCoverage value, {
    String? approval,
  }) => ChapterAudioCoverage(
    clips: value.clips,
    available: value.available,
    bytes: value.bytes,
    revision: value.revision,
    downloadApproval: approval,
  );

  @override
  Future<void> download(
    SpeechServer server,
    String text,
    void Function(int completed, int total) progress, {
    String? approval,
    SpeechDownloadControl? control,
  }) => _send('download', (id) async {
    _downloadControl = control;
    final db = await EngineDatabase().path;
    final destination = encodeSpeechServer(server);
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    final Uint32List plan;
    if (approval != null) {
      final Future<SpeechDownloadReview?> request = api.speechCacheReviewedPlan(
        db: db,
        server: destination,
        passage: text,
        platform: platform,
        approval: approval,
      );
      final reviewed = await request;
      if (reviewed == null) {
        throw const SynthesisFailure('cachePlan', null, SpeechIssue.stale);
      }
      plan = reviewed.missing;
    } else {
      if (_supportsReview == true) {
        throw const SynthesisFailure('cachePlan', null, SpeechIssue.stale);
      }
      plan = await api.speechCacheDownloadPlan(
        db: db,
        server: destination,
        passage: text,
        platform: platform,
      );
    }
    if (_pending != id) {
      throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
    }
    if (plan.length.isOdd || plan.length > 1024) {
      throw const SynthesisFailure('cachePlan');
    }
    // A fully cached chapter needs neither a keychain request nor synthesis.
    if (plan.isEmpty) return;
    for (var i = 0; i < plan.length; i += 2) {
      final start = plan[i];
      final end = plan[i + 1];
      if (end <= start || end > text.length || i > 0 && start < plan[i - 1]) {
        throw const SynthesisFailure('cachePlan');
      }
    }
    final total = plan.length ~/ 2;
    progress(0, total);
    for (var i = 0; i < plan.length;) {
      if (control != null) await control.checkpoint();
      if (_pending != id || control?.cancelled == true) {
        throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
      }
      if (control?.paused == true) continue;
      final secret = await deviceSpeechKeys.read(server);
      if (_pending != id || control?.cancelled == true) {
        throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
      }
      // A pause during the keychain read must not hold a credential across
      // the pause or let a new synthesis start. Re-read it after resume.
      if (control?.paused == true) continue;
      final request = _clipRequest = newSpeechToken();
      final clip = text.substring(plan[i], plan[i + 1]);
      if (secret != null) {
        await protected.speechAuthenticated(
          db: db,
          server: destination,
          passage: clip,
          action: 'download',
          approved: true,
          requestId: request,
          secret: secret,
        );
      } else {
        await api.speechCache(
          db: db,
          server: destination,
          passage: clip,
          action: 'download',
          approved: true,
          requestId: request,
        );
      }
      if (_pending != id) {
        throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
      }
      progress(i ~/ 2 + 1, total);
      i += 2;
    }
  });

  @override
  Future<WaveMetadata> probe(SpeechServer server, String sample) =>
      _send('probe', (id) async {
        final secret = await deviceSpeechKeys.read(server);
        if (_pending != id) throw const SynthesisFailure('cancelled');
        final result = secret == null
            ? await api.speechProbe(
                server: encodeSpeechServer(server),
                passage: sample,
                approved: true,
                requestId: id,
              )
            : await protected.speechProbeAuthenticated(
                server: encodeSpeechServer(server),
                passage: sample,
                approved: true,
                requestId: id,
                secret: secret,
              );
        return WaveMetadata(
          sampleRate: result.sampleRate,
          channels: result.channels,
          bitsPerSample: result.bitsPerSample,
          bytes: result.bytes,
          durationSeconds: result.durationSeconds,
        );
      });

  Future<T> _send<T>(String operation, Future<T> Function(String) send) =>
      speechCall(operation, () async {
        cancel();
        final id = _pending = newSpeechToken();
        void check() {
          if (_pending != id) {
            throw SynthesisFailure(operation, null, SpeechIssue.cancelled);
          }
        }

        try {
          await ensureEngine();
          check();
          final result = await send(id);
          check();
          return result;
        } finally {
          if (_pending == id) {
            _pending = null;
            _clipRequest = null;
            _downloadControl = null;
          }
        }
      });

  @override
  void cancel() {
    final id = _pending;
    if (id == null) return;
    _pending = null;
    _downloadControl?.cancel();
    _downloadControl = null;
    unawaited(_cancel(_clipRequest ?? id));
    _clipRequest = null;
  }

  Future<void> _cancel(String id) async {
    try {
      await ensureEngine();
      await api.speechCancel(requestId: id);
    } catch (_) {
      // A lost cancellation acknowledgment cannot reactivate local playback.
    }
  }
}
