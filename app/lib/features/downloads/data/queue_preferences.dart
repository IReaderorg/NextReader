import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/downloads.dart';

/// A checkpoint contains only book references and chapter ordinals. The
/// chapter body is committed in the library before the worker advances.
class QueuePreferences implements QueueStore {
  QueuePreferences(this.preferences);

  final SharedPreferences? preferences;
  static const _key = 'downloads.v1';
  static const _limit = 512 * 1024;
  String? _session;

  @override
  Future<List<DownloadJob>> load() async {
    final raw = preferences?.getString(_key) ?? _session;
    if (raw == null) return const [];
    if (raw.length > _limit) throw const FormatException('Invalid queue.');
    final entries = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final ids = <int>{};
    return [
      for (final json in entries)
        if (ids.add(json['id'] as int))
          DownloadJob(
            bookId: json['id'] as int,
            title: json['title'] as String,
            chapters: (json['chapters'] as List).cast<int>(),
            completed: json['completed'] as int,
            state: DownloadState.values.byName(json['state'] as String),
            failure: json['failure'] as String?,
          )
        else
          throw const FormatException('Duplicate queue entry.'),
    ];
  }

  @override
  Future<void> save(List<DownloadJob> items) async {
    final raw = jsonEncode([
      for (final job in items)
        {
          'id': job.bookId,
          'title': job.title,
          'chapters': job.chapters,
          'completed': job.completed,
          'state': job.state.name,
          if (job.failure != null) 'failure': job.failure,
        },
    ]);
    if (raw.length > _limit) throw const FormatException('Queue full.');
    final prefs = preferences;
    if (prefs == null) {
      _session = raw;
      return;
    }
    try {
      if (items.isEmpty
          ? await prefs.remove(_key)
          : await prefs.setString(_key, raw)) {
        return;
      }
      throw StateError('Cannot save downloads.');
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
  }
}
