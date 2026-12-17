import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/repositories/directory.dart';
import '../../domain/source.dart';

/// One preference for the complete ordered list. Publishers' manifests,
/// extension data and permissions never enter this record.
final class RepositoryPreferences implements RepositoryStore {
  const RepositoryPreferences();
  static const key = 'sourceRepositories.v1';

  @override
  Future<List<RepositoryPin>> load() async {
    final preferences = await SharedPreferences.getInstance();
    try {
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
              checkedAt: checked == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(checked, isUtc: true),
            );
          })
          .toList(growable: false);
    } catch (_) {
      throw const SourceFailure('Couldn’t read the saved repositories.');
    }
  }

  @override
  Future<void> save(List<RepositoryPin> next) async {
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
        },
    ]);
    if (!await preferences.setString(key, raw)) {
      throw const SourceFailure('Couldn’t save the repository list.');
    }
  }
}
