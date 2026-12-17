import 'dart:async';

import 'source.dart';

class InstalledSource {
  const InstalledSource(this.source, this.repository, this.enabled);
  final Source source;
  final Uri? repository;
  final bool enabled;
}

abstract interface class SourceRepository {
  Future<List<InstalledSource>> load();
  Future<void> save(List<InstalledSource> entries);
}

/// Share one snapshot between discovery and management. Publish a mutation
/// only after storage confirms the complete replacement was saved.
class SourceRegistry {
  SourceRegistry(this.repository);
  final SourceRepository repository;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  List<InstalledSource> _entries = [];
  List<InstalledSource> get entries => _entries;
  Future<void>? _loading;
  bool _writing = false;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      _entries = List.unmodifiable(await repository.load());
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  InstalledSource? find(String id) =>
      entries.where((e) => e.source.id == id).firstOrNull;

  Future<void> install(List<Source> sources, Uri? origin) async {
    await load();
    final merged = {for (final entry in entries) entry.source.id: entry};
    for (final source in sources) {
      final old = merged[source.id];
      if (old != null) {
        if (old.source.edition?.packageName != source.edition?.packageName ||
            old.source.edition?.format != source.edition?.format) {
          throw SourceFailure(
            'Remove ${old.source.name} before changing its format.',
          );
        }
        if (old.source.base.origin != source.base.origin ||
            old.source.script?.url.origin != source.script?.url.origin ||
            old.repository != origin) {
          throw SourceFailure(
            'Remove ${old.source.name} before switching its origin.',
          );
        }
        if (old.source.version > source.version) {
          throw SourceFailure(
            'A newer version of ${source.name} is already installed.',
          );
        }
      }
      merged[source.id] = InstalledSource(source, origin, old?.enabled ?? true);
    }
    await _write(merged.values.toList());
  }

  Future<void> enable(String id, bool enabled) async {
    await load();
    await _write([
      for (final e in entries)
        if (e.source.id == id)
          InstalledSource(e.source, e.repository, enabled)
        else
          e,
    ]);
  }

  Future<void> remove(String id) async {
    await load();
    await _write(entries.where((e) => e.source.id != id).toList());
  }

  Future<void> _write(List<InstalledSource> next) async {
    if (_writing) {
      throw const SourceFailure('Another source update is still in progress.');
    }
    _writing = true;
    try {
      await repository.save(next);
      _entries = List.unmodifiable(next);
      _changes.add(null);
    } finally {
      _writing = false;
    }
  }
}
