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

abstract interface class SourceVisibilityStore {
  Future<bool> loadShowAdult();
  Future<void> saveShowAdult(bool value);
}

abstract interface class WasmSourceActions {
  Future<void> setEnabled(String id, bool enabled);
  Future<void> uninstall(String id);
}

/// The adapter owns the exact host receipt reviewed by the user.
typedef SourceRollbackCandidate = ({
  InstalledSource previous,
  Future<InstalledSource> Function({required bool consent}) restore,
});

abstract interface class SourceRollback {
  Future<SourceRollbackCandidate?> rollbackCandidate(Source current);
}

/// Share one snapshot between discovery, downloads, migration and management.
class SourceRegistry {
  SourceRegistry(this.repository, {this.visibility, this.actions});
  final SourceRepository repository;
  final SourceVisibilityStore? visibility;
  final WasmSourceActions? actions;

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
        if (entry.source.adult)
          InstalledSource(entry.source, entry.repository, entry.enabled)
        else
          entry,
    ]);
    _changes.add(null);
  }

  bool allows(bool adult) => _visible || !adult;

  List<WasmRepoEntry> visibleEntries(List<WasmRepoEntry> entries) => _visible
      ? entries
      : entries.where((e) => !e.adult).toList(growable: false);

  void _publish(List<InstalledSource> entries) {
    _all = List.unmodifiable(entries);
    _entries = List.unmodifiable(_all.where((e) => allows(e.source.adult)));
  }

  SourceVisibilityStore? get _visibilityStore =>
      visibility ??
      (repository is SourceVisibilityStore
          ? repository as SourceVisibilityStore
          : null);

  Future<void> setShowAdult(bool value) async {
    await load();
    if (_writing) {
      throw const SourceFailure(SourceIssue.busy);
    }
    if (value == showAdult) return;
    _writing = true;
    try {
      await _visibilityStore?.saveShowAdult(value);
      _showAdult = value;
      _republish();
    } finally {
      _writing = false;
    }
  }

  Future<void>? _loading;
  bool _writing = false;

  Future<void> load() => _loading ??= _load();

  Future<void> reload() async {
    _loading = null;
    await load();
    _changes.add(null);
  }

  Future<void> _load() async {
    try {
      if (_visibilityStore case final prefs?) {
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

  bool _current(InstalledSource item) =>
      identical(find(item.source.id), item) && allows(item.source.adult);

  Future<SourceRollbackCandidate?> previousVersion(InstalledSource item) async {
    final backend = repository;
    if (backend is! SourceRollback ||
        item.source.sha256.isEmpty ||
        !_current(item)) {
      return null;
    }
    final review = await (backend as SourceRollback).rollbackCandidate(
      item.source,
    );
    if (review == null || !_current(item)) return null;
    final previous = review.previous.source;
    if (previous.id != item.source.id ||
        previous.adult != item.source.adult ||
        !allows(previous.adult) ||
        previous.sha256.isEmpty ||
        previous.sha256 == item.source.sha256) {
      throw const SourceFailure(
        SourceIssue.rollbackInvalid,
        operation: SourceOperation.rollback,
      );
    }
    return review;
  }

  Future<void> rollback(
    InstalledSource item,
    SourceRollbackCandidate review, {
    required bool consent,
  }) async {
    if (_writing) throw const SourceFailure(SourceIssue.busy);
    final previous = review.previous.source;
    if (!consent ||
        !_current(item) ||
        previous.id != item.source.id ||
        previous.adult != item.source.adult ||
        !allows(previous.adult)) {
      throw const SourceFailure(
        SourceIssue.staleModule,
        operation: SourceOperation.rollback,
      );
    }
    _writing = true;
    try {
      final restored = await review.restore(consent: consent);
      try {
        await reload();
      } catch (error, stack) {
        Error.throwWithStackTrace(
          SourceFailure(
            SourceIssue.rollbackUnverified,
            operation: SourceOperation.rollback,
            cause: error,
          ),
          stack,
        );
      }
      bool sameGrants(List<String> first, List<String> second) =>
          first.length == second.length &&
          first.indexed.every((entry) => second[entry.$1] == entry.$2);
      bool matches(InstalledSource? live) =>
          live != null &&
          live.enabled == item.enabled &&
          live.source.id == previous.id &&
          live.source.version == previous.version &&
          live.source.sha256 == previous.sha256 &&
          live.source.adult == previous.adult &&
          sameGrants(live.source.effectiveOrigins, previous.effectiveOrigins) &&
          sameGrants(live.source.coverOrigins, previous.coverOrigins) &&
          live.repository == review.previous.repository;
      if (!matches(restored) || !matches(find(previous.id))) {
        throw const SourceFailure(
          SourceIssue.rollbackUnverified,
          operation: SourceOperation.rollback,
        );
      }
    } finally {
      _writing = false;
    }
  }

  Future<void> install(List<Source> sources, Uri? origin) async {
    await load();
    final merged = {for (final entry in _all) entry.source.id: entry};
    for (final source in sources) {
      final old = merged[source.id];
      if (!allows(source.adult) || (old != null && !allows(old.source.adult))) {
        throw const SourceFailure(SourceIssue.locked);
      }
      if (old != null && old.source.adult != source.adult) {
        throw const SourceFailure(SourceIssue.rating);
      }
      if (old != null) {
        if (old.source.base.origin != source.base.origin ||
            old.repository != origin) {
          throw const SourceFailure(SourceIssue.originReplacement);
        }
        if (old.source.version > source.version) {
          throw const SourceFailure(SourceIssue.downgrade);
        }
      }
      merged[source.id] = InstalledSource(source, origin, old?.enabled ?? true);
    }
    await _write(merged.values.toList());
  }

  Future<void> enable(String id, bool enabled) async {
    await load();
    if (actions case final native?) {
      if (_writing) {
        throw const SourceFailure(SourceIssue.busy);
      }
      _writing = true;
      try {
        await native.setEnabled(id, enabled);
        _publish(await repository.load());
        _changes.add(null);
      } finally {
        _writing = false;
      }
      return;
    }
    await _write([
      for (final e in _all)
        if (e.source.id == id && allows(e.source.adult))
          InstalledSource(e.source, e.repository, enabled)
        else
          e,
    ]);
  }

  Future<void> remove(String id) async {
    await load();
    if (actions case final native?) {
      if (_writing) {
        throw const SourceFailure(SourceIssue.busy);
      }
      _writing = true;
      try {
        await native.uninstall(id);
        _publish(await repository.load());
        _changes.add(null);
      } finally {
        _writing = false;
      }
      return;
    }
    await _write(
      _all.where((e) => e.source.id != id || !allows(e.source.adult)).toList(),
    );
  }

  Future<void> _write(List<InstalledSource> next) async {
    if (_writing) {
      throw const SourceFailure(SourceIssue.busy);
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
