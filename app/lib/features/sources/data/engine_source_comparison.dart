import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/wire.dart' as wire;
import '../domain/source.dart';
import '../domain/source_comparison.dart';
import 'wasm_backend_native.dart';

/// The same Rust job drives HTTP and native clients. Only the WebView handoff
/// differs. Never expose a host marker or a source error to the screen.
final class EngineSourceComparison implements SourceComparator {
  const EngineSourceComparison(this._backend);

  final NativeWasmBackend _backend;

  @override
  Future<SourceComparisonResult?> compare({
    required String title,
    required List<Source> sources,
    required String? currentSourceId,
    required bool Function() cancelled,
    required void Function(int done, int total) onProgress,
  }) async {
    final selected = {for (final source in sources) source.id: source};
    Source resolve(String id) =>
        selected[id] ??
        (throw const ComparisonFailure(ComparisonIssue.changed));

    try {
      final dir = await _backend.sourceDirectory;
      if (cancelled()) return null;
      final token = await api.wasmCompareStart(
        dir: dir,
        query: title,
        sources: [
          for (final source in sources)
            wire.ComparisonSource(id: source.id, sha256: source.sha256),
        ],
        currentSourceId: currentSourceId,
      );
      try {
        String? challengeId;
        bool? verified;
        var lastDone = -1;
        while (!cancelled()) {
          final state = await api.wasmComparePoll(
            dir: dir,
            token: token,
            challengeId: challengeId,
            verified: verified,
          );
          if (cancelled()) return null;
          if (state.finished) {
            return SourceComparisonResult(
              entries: List.unmodifiable([
                for (final row in state.entries)
                  _entry(resolve(row.sourceId), row),
              ]),
              unavailable: List.unmodifiable(state.unavailable.map(resolve)),
            );
          }
          if (lastDone != state.done) {
            onProgress(state.done, state.total);
            lastDone = state.done;
          }
          final challenge = state.challenge;
          challengeId = challenge?.id;
          verified = null;
          if (challenge == null) {
            await Future<void>.delayed(const Duration(milliseconds: 180));
            continue;
          }
          final source = resolve(challenge.sourceId);
          verified = true;
          if (!kIsWeb && challenge.marker.isNotEmpty) {
            try {
              await _backend.verifyChallenge(
                source.id,
                challenge.marker,
                cancelled: cancelled,
              );
            } catch (_) {
              // Declining this source must allow the others to complete.
              verified = false;
            }
          }
        }
        return null;
      } finally {
        try {
          await api.wasmCompareCancel(dir: dir, token: token);
        } catch (_) {
          // A disconnected server expires abandoned tokens. Preserve the
          // result or original failure if releasing its token also fails.
        }
      }
    } on ComparisonFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'comparison.invalid' => ComparisonIssue.invalid,
        'comparison.busy' => ComparisonIssue.busy,
        'comparison.stale' => ComparisonIssue.changed,
        _ => ComparisonIssue.failed,
      };
      Error.throwWithStackTrace(ComparisonFailure(issue, error), stack);
    }
  }

  SourceComparisonEntry _entry(Source source, wire.ComparisonEntry row) =>
      SourceComparisonEntry(
        source: source,
        book: _backend.mapBook(
          source,
          key: row.bookKey,
          title: row.title,
          author: row.author,
          coverUrl: row.coverUrl,
        ),
        isCurrentSource: row.isCurrentSource,
        chapterCount: row.chapterCount,
        latestChapter: row.latestChapter,
      );
}
