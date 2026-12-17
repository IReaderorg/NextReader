import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/registry.dart';
import '../domain/source.dart';
import 'source_codec.dart';

class PreferenceStore implements SourceRepository {
  static const _key = 'sources.v1';

  @override
  Future<List<InstalledSource>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    final record = jsonDecode(raw) as Json;
    final rules = decodeSources(record['rules'] as String);
    if (rules.rejected > 0 || rules.extensions.isNotEmpty) {
      throw const SourceFailure('Cannot read the saved sources.');
    }
    final origins = record['repositories'] as Json;
    final disabled = (record['disabled'] as List<Object?>).toSet();
    return [
      for (final source in rules.sources)
        InstalledSource(
          source,
          origins[source.id] == null
              ? null
              : sourceUrl(origins[source.id] as String),
          !disabled.contains(source.id),
        ),
    ];
  }

  @override
  Future<void> save(List<InstalledSource> entries) async {
    final encoded = encodeSources(entries.map((e) => e.source));
    if (entries.length > 500 ||
        utf8.encode(encoded).length > maxManifestBytes) {
      throw const SourceFailure(
        'Source storage is full. Remove unused sources and retry.',
      );
    }
    final json = jsonEncode({
      'rules': encoded,
      'repositories': {
        for (final e in entries)
          if (e.repository != null) e.source.id: e.repository.toString(),
      },
      'disabled': [
        for (final e in entries)
          if (!e.enabled) e.source.id,
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    final ok = entries.isEmpty
        ? await prefs.remove(_key)
        : await prefs.setString(_key, json);
    if (!ok) {
      await prefs.reload();
      throw const SourceFailure('Source changes could not be saved.');
    }
  }
}
