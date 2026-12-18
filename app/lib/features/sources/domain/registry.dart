import 'dart:async';

import 'source.dart';
import 'user_source.dart';

class InstalledSource {
  const InstalledSource(this.source, this.repository, this.enabled);
  final Source source;
  final Uri? repository;
  final bool enabled;
  bool get editable => repository == null && source is UserSource;
}

abstract interface class SourceRepository {
  Future<List<InstalledSource>> load();
  Future<void> save(List<InstalledSource> entries);
}

abstract interface class SourceVisibilityStore {
  Future<bool> loadShowAdult();
  Future<void> saveShowAdult(bool value);
}

/// Share one snapshot between discovery and management. Publish a mutation
/// only after storage confirms the complete replacement was saved.
class SourceRegistry {
  SourceRegistry(this.repository);
  final SourceRepository repository;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  List<InstalledSource> _all = const [];
  List<InstalledSource> _entries = const [];
  List<InstalledSource> get entries => _entries;
  bool _showAdult = false;
  bool get showAdult => _showAdult;
  bool _restricted = false;
  bool get _visible => showAdult && !_restricted;

  void restrictAdult(bool restricted) {
    if (_restricted == restricted) return;
    _restricted = restricted;
    _republish();
  }

  void _republish() {
    _publish([
      for (final entry in _all)
        if (entry.source.edition?.adult == true)
          InstalledSource(entry.source, entry.repository, entry.enabled)
        else
          entry,
    ]);
    _changes.add(null);
  }

  Set<String> get scriptDigests => {
    for (final entry in _all)
      if (entry.source.script case final script?) script.sha256,
  };

  bool allows(ExtensionListing? entry) => _visible || entry?.adult != true;

  SourceBatch visible(SourceBatch batch) => _visible
      ? batch
      : (
          sources: batch.sources
              .where((s) => allows(s.edition))
              .toList(growable: false),
          extensions: batch.extensions.where(allows).toList(growable: false),
          rejected: batch.rejected,
        );

  void _publish(List<InstalledSource> entries) {
    _all = List.unmodifiable(entries);
    // Keep a stable identity between real mutations. The worker uses this
    // snapshot to invalidate grants while a script is running.
    _entries = List.unmodifiable(_all.where((e) => allows(e.source.edition)));
  }

  Future<void> setShowAdult(bool value) async {
    await load();
    if (_writing) {
      throw const SourceFailure('Another source update is still in progress.');
    }
    if (value == showAdult) return;
    _writing = true;
    try {
      if (repository case final SourceVisibilityStore prefs) {
        await prefs.saveShowAdult(value);
      }
      _showAdult = value;
      _republish();
    } finally {
      _writing = false;
    }
  }

  Future<void>? _loading;
  bool _writing = false;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      if (repository case final SourceVisibilityStore prefs) {
        _showAdult = await prefs.loadShowAdult();
      }
      _publish(await repository.load());
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  InstalledSource? find(String id) =>
      entries.where((e) => e.source.id == id).firstOrNull;

  Future<void> install(List<Source> sources, Uri? origin) async {
    await load();
    final merged = {for (final entry in _all) entry.source.id: entry};
    for (final source in sources) {
      final old = merged[source.id];
      if (!allows(source.edition) || !allows(old?.source.edition)) {
        throw const SourceFailure(
          'This source is hidden in Security & privacy.',
        );
      }
      if (old != null && old.source.edition?.adult != source.edition?.adult) {
        throw const SourceFailure(
          'Remove the previous edition before changing the content rating.',
        );
      }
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
      merged[source.id] = InstalledSource(
        source,
        origin,
        old?.enabled ?? (source is! UserSource || source.initiallyEnabled),
      );
    }
    await _write(merged.values.toList());
  }

  List<InstalledSource> get userSources =>
      List.unmodifiable(entries.where((entry) => entry.editable));

  /// Editors hold the expected installation, never just an ID. A concurrent
  /// change requires review before another write can replace those rules.
  Future<void> saveUserSource(
    UserSource source, {
    InstalledSource? replacing,
  }) async {
    await load();
    final current = _all
        .where((entry) => entry.source.id == source.id)
        .firstOrNull;
    if (!identical(current, replacing)) {
      throw SourceFailure(
        replacing == null
            ? 'This source already exists. Edit the installed entry instead.'
            : 'The source changed. Reopen it before saving.',
      );
    }
    if (replacing != null &&
        (!replacing.editable ||
            replacing.source.base.origin != source.base.origin ||
            replacing.source.version > source.version)) {
      throw const SourceFailure(
        'Create a separate source for a different website.',
      );
    }
    final saved = InstalledSource(source, null, source.initiallyEnabled);
    await _write([
      for (final entry in _all) identical(entry, replacing) ? saved : entry,
      if (replacing == null) saved,
    ]);
  }

  Future<void> removeUserSources(List<InstalledSource> selected) async {
    final expected = selected.toSet();
    if (expected.isEmpty) return;
    await load();
    if (!userSources.toSet().containsAll(expected)) {
      throw const SourceFailure('The source list changed. Review it again.');
    }
    await _write(_all.where((item) => !expected.contains(item)).toList());
  }

  Future<void> enable(String id, bool enabled) async {
    await load();
    await _write([
      for (final e in _all)
        if (e.source.id == id && allows(e.source.edition))
          InstalledSource(e.source, e.repository, enabled)
        else
          e,
    ]);
  }

  Future<void> remove(String id) async {
    await load();
    await _write(
      _all
          .where((e) => e.source.id != id || !allows(e.source.edition))
          .toList(),
    );
  }

  Future<void> _write(List<InstalledSource> next) async {
    if (_writing) {
      throw const SourceFailure('Another source update is still in progress.');
    }
    _writing = true;
    try {
      await repository.save(next);
      _publish(next);
      _changes.add(null);
    } finally {
      _writing = false;
    }
  }
}
