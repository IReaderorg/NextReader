import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/repositories/directory.dart';
import '../../domain/source.dart';

/// One preference for the complete ordered list. Publishers' manifests,
/// extension data and permissions never enter this record.
final class RepositoryPreferences implements RepositoryStore {
  const RepositoryPreferences();
  static const key = 'sourceRepositories.v1';
  static const _lastExtractorSyncKey = 'omnira.extractors.last_sync_ms';

  /// An explicitly empty list must survive removal of the final repository.
  Future<bool> hasSavedList() async =>
      (await SharedPreferences.getInstance()).containsKey(key);

  Future<DateTime?> lastExtractorSync() async {
    try {
      final ms = (await SharedPreferences.getInstance()).getInt(
        _lastExtractorSyncKey,
      );
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveLastExtractorSync(DateTime at) async {
    try {
      await (await SharedPreferences.getInstance()).setInt(
        _lastExtractorSyncKey,
        at.millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  @override
  Future<List<RepositoryPin>> load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(key);
      if (raw == null) return [];
      if (raw.length > 512 * 1024) throw const FormatException();
      final rows = jsonDecode(raw) as List<Object?>;
      if (rows.length > RepositoryDirectory.maxPins) {
        throw const FormatException();
      }
      return rows
          .cast<Map<String, Object?>>()
          .map((row) {
            final checked = row['checked'] as int?;
            return RepositoryPin(
              name: row['name'] as String,
              url: row['url'] as String,
              enabled: row['enabled'] as bool,
              count: row['count'] as int?,
              indexCount: row['indexCount'] as int? ?? 1,
              partial: row['partial'] as bool? ?? false,
              checkedAt: checked == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(checked, isUtc: true),
            );
          })
          .toList(growable: false);
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.repoRead,
          operation: SourceOperation.repositoryRead,
          cause: error,
        ),
        stack,
      );
    }
  }

  @override
  Future<void> save(List<RepositoryPin> next) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = jsonEncode([
        for (final pin in next)
          {
            'name': pin.name,
            'url': pin.url.toString(),
            'enabled': pin.enabled,
            if (pin.checkedAt != null)
              'checked': pin.checkedAt!.millisecondsSinceEpoch,
            if (pin.count != null) 'count': pin.count,
            if (pin.indexCount != 1) 'indexCount': pin.indexCount,
            if (pin.partial) 'partial': true,
          },
      ]);
      if (await preferences.setString(key, raw)) return;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.repoSave,
          operation: SourceOperation.repositorySave,
          cause: error,
        ),
        stack,
      );
    }
    throw const SourceFailure(
      SourceIssue.repoSave,
      operation: SourceOperation.repositorySave,
    );
  }
}
