import '../source.dart';

typedef RepositoryPreview = ({WasmRepoIndex index, Uri origin});
typedef RepositoryReport = ({RepositoryPin pin, WasmRepoIndex index});

/// A pin approves one external HTTPS `index.json` URL.
/// Zero repositories are preinstalled in Omnira.
final class RepositoryPin {
  RepositoryPin({
    required String name,
    required String url,
    this.enabled = true,
    this.checkedAt,
    this.count,
    this.indexCount = 1,
    this.partial = false,
  }) : name = name.trim(),
       url = indexUrl(url.trim()) {
    if (this.name.isEmpty ||
        this.name.length > 80 ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
            .hasMatch(this.name)) {
      throw const SourceFailure(SourceIssue.repoName);
    }
    if ((checkedAt == null) != (count == null) ||
        indexCount < 1 ||
        indexCount > 4 ||
        checkedAt == null && (indexCount != 1 || partial) ||
        count != null && (count! < 0 || count! > 500 * indexCount)) {
      throw const SourceFailure(SourceIssue.repoRead);
    }
  }

  final String name;
  final Uri url;
  final bool enabled;
  final DateTime? checkedAt;
  final int? count;
  final int indexCount;
  final bool partial;

  static Uri indexUrl(String input) {
    const problem = SourceFailure(SourceIssue.invalidLink);
    if (RegExp(r'[\s#\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
        .hasMatch(input)) {
      throw problem;
    }
    try {
      final uri = sourceUrl(input);
      if (uri.host.length > 253 ||
          uri.host.split('.').any((s) => s.length > 63 || s.endsWith('-'))) {
        throw problem;
      }
      return uri;
    } on FormatException {
      throw problem;
    }
  }

  RepositoryPin _change({bool? enabled, String? name, WasmRepoIndex? index}) =>
      RepositoryPin(
        name: name ?? this.name,
        url: url.toString(),
        enabled: enabled ?? this.enabled,
        checkedAt: index == null ? checkedAt : DateTime.now().toUtc(),
        count: index?.current.length ?? count,
        indexCount: index?.indexCount ?? indexCount,
        partial: index?.partial ?? partial,
      );
}

abstract interface class RepositoryStore {
  Future<List<RepositoryPin>> load();
  Future<void> save(List<RepositoryPin> next);
}

final class RepositoryDirectory {
  RepositoryDirectory(
    this._store, {
    required this.fetchIndex,
    this.fetchCachedIndex,
    this.onForget,
  });
  final RepositoryStore _store;
  final Future<WasmRepoIndex> Function(Uri) fetchIndex;
  final Future<WasmRepoIndex> Function(Uri)? fetchCachedIndex;
  final Future<void> Function(Uri)? onForget;
  static const maxPins = 64;
  List<RepositoryPin> _pins = const [];
  List<RepositoryPin> get pins => _pins;
  final _pending = <RepositoryPin>{};
  bool _writing = false;
  bool _loaded = false;
  Future<void>? _loading;

  Future<void> load() {
    // Share only an in-flight read. A completed Future retains the first
    // caller's zone, which may no longer be processing microtasks.
    if (_loaded) return Future.value();
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<void> _load() async {
    final stored = await _store.load();
    _validate(stored);
    _pins = List.unmodifiable(stored);
    _loaded = true;
  }

  static void _validate(List<RepositoryPin> pins) {
    if (pins.length > maxPins) {
      throw const SourceFailure(SourceIssue.repoLimit);
    }
    if (pins.map((p) => p.url).toSet().length != pins.length) {
      throw const SourceFailure(SourceIssue.repoDuplicate);
    }
  }

  int _index(RepositoryPin pin) {
    final index = _pins.indexOf(pin);
    if (index < 0) {
      throw const SourceFailure(SourceIssue.repoChanged);
    }
    return index;
  }

  Future<void> _commit(List<RepositoryPin> next, {Uri? removed}) async {
    if (_writing) {
      throw const SourceFailure(SourceIssue.repoBusy);
    }
    _validate(next);
    final snapshot = List<RepositoryPin>.unmodifiable(next);
    _writing = true;
    try {
      if (removed != null && !removed.hasQuery) await onForget?.call(removed);
      await _store.save(snapshot);
      _pins = snapshot;
    } finally {
      _writing = false;
    }
  }

  Future<void> save(String name, String url, {RepositoryPin? previous}) async {
    final entry = RepositoryPin(
      name: name,
      url: url,
      enabled: previous?.enabled ?? true,
    );
    final next = List.of(_pins);
    if (previous == null) {
      next.add(entry);
    } else {
      next[_index(previous)] = entry.url == previous.url
          ? previous._change(name: name)
          : entry;
    }
    await _commit(
      next,
      removed: previous?.url == entry.url ? null : previous?.url,
    );
  }

  Future<void> remove(RepositoryPin pin) async {
    await _commit(List.of(_pins)..removeAt(_index(pin)), removed: pin.url);
  }

  Future<void> move(RepositoryPin pin, int index) async {
    final next = List.of(_pins)..removeAt(_index(pin));
    if (index < 0 || index > next.length) {
      throw const SourceFailure(SourceIssue.repoChanged);
    }
    await _commit(next..insert(index, pin));
  }

  Future<void> _replace(RepositoryPin pin, RepositoryPin next) async {
    await _commit(List.of(_pins)..[_index(pin)] = next);
  }

  Future<void> setEnabled(RepositoryPin pin, bool enabled) =>
      _replace(pin, pin._change(enabled: enabled));

  bool active(RepositoryPin pin) => pin.enabled && _pins.contains(pin);

  Future<RepositoryReport> refresh(RepositoryPin pin) =>
      _fetch(pin, cached: false);

  /// Loads from the local persistent disk cache when available (0 network
  /// requests), falling back to a remote fetch only if uncached or expired.
  Future<RepositoryReport> loadCached(RepositoryPin pin) =>
      _fetch(pin, cached: true);

  Future<RepositoryReport> _fetch(
    RepositoryPin pin, {
    required bool cached,
  }) async {
    if (!active(pin) || _writing || !_pending.add(pin)) {
      throw const SourceFailure(SourceIssue.repoUnavailable);
    }
    try {
      final reader = cached ? (fetchCachedIndex ?? fetchIndex) : fetchIndex;
      final index = await reader(pin.url);
      if (!active(pin)) {
        throw const SourceFailure(SourceIssue.repoChanged);
      }
      final updated = pin._change(index: index);
      await _replace(pin, updated);
      return (pin: updated, index: index);
    } finally {
      _pending.remove(pin);
    }
  }
}
