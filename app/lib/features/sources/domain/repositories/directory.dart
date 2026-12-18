import '../source.dart';

typedef RepositoryPreview = ({WasmRepoIndex index, Uri origin});
typedef RepositoryReport = ({RepositoryPin pin, WasmRepoIndex index});

/// A pin approves one external HTTPS `index.json` URL.
/// Zero repositories are preinstalled in NextReader.
final class RepositoryPin {
  RepositoryPin({
    required String name,
    required String url,
    this.enabled = true,
    this.checkedAt,
    this.count,
  }) : name = name.trim(),
       url = _index(url.trim()) {
    if (this.name.isEmpty ||
        this.name.length > 80 ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
            .hasMatch(this.name)) {
      throw const SourceFailure('Enter a name of up to 80 characters.');
    }
    if ((checkedAt == null) != (count == null) ||
        count != null && (count! < 0 || count! > 500)) {
      throw const SourceFailure('Couldn’t read the last repository check.');
    }
  }

  final String name;
  final Uri url;
  final bool enabled;
  final DateTime? checkedAt;
  final int? count;

  static Uri _index(String input) {
    const problem = SourceFailure(
      'Enter a public HTTPS index URL without credentials or a fragment.',
    );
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

  RepositoryPin _change({bool? enabled, String? name, int? count}) =>
      RepositoryPin(
        name: name ?? this.name,
        url: url.toString(),
        enabled: enabled ?? this.enabled,
        checkedAt: count == null ? checkedAt : DateTime.now().toUtc(),
        count: count ?? this.count,
      );
}

abstract interface class RepositoryStore {
  Future<List<RepositoryPin>> load();
  Future<void> save(List<RepositoryPin> next);
}

final class RepositoryDirectory {
  RepositoryDirectory(this._store, {required this.fetchIndex});
  final RepositoryStore _store;
  final Future<WasmRepoIndex> Function(Uri) fetchIndex;
  static const maxPins = 64;
  List<RepositoryPin> _pins = const [];
  List<RepositoryPin> get pins => _pins;
  final _pending = <RepositoryPin>{};
  bool _writing = false;
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final stored = await _store.load();
      _validate(stored);
      _pins = List.unmodifiable(stored);
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  static void _validate(List<RepositoryPin> pins) {
    if (pins.length > maxPins) {
      throw const SourceFailure('Remove a repository before adding more.');
    }
    if (pins.map((p) => p.url).toSet().length != pins.length) {
      throw const SourceFailure('This repository is already saved.');
    }
  }

  int _index(RepositoryPin pin) {
    final index = _pins.indexOf(pin);
    if (index < 0) {
      throw const SourceFailure('The repository changed. Open it again.');
    }
    return index;
  }

  Future<void> _commit(List<RepositoryPin> next) async {
    if (_writing) {
      throw const SourceFailure('Another repository change is in progress.');
    }
    _validate(next);
    final snapshot = List<RepositoryPin>.unmodifiable(next);
    _writing = true;
    try {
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
    await _commit(next);
  }

  Future<void> remove(RepositoryPin pin) async {
    await _commit(List.of(_pins)..removeAt(_index(pin)));
  }

  Future<void> move(RepositoryPin pin, int index) async {
    final next = List.of(_pins)..removeAt(_index(pin));
    if (index < 0 || index > next.length) {
      throw const SourceFailure('Invalid position.');
    }
    await _commit(next..insert(index, pin));
  }

  Future<void> _replace(RepositoryPin pin, RepositoryPin next) async {
    await _commit(List.of(_pins)..[_index(pin)] = next);
  }

  Future<void> setEnabled(RepositoryPin pin, bool enabled) =>
      _replace(pin, pin._change(enabled: enabled));

  bool active(RepositoryPin pin) => pin.enabled && _pins.contains(pin);

  Future<RepositoryReport> refresh(RepositoryPin pin) async {
    if (!active(pin) || _writing || !_pending.add(pin)) {
      throw const SourceFailure(
        'This repository is unavailable or already refreshing.',
      );
    }
    try {
      final index = await fetchIndex(pin.url);
      if (!active(pin)) {
        throw const SourceFailure('The repository changed. Open it again.');
      }
      final updated = pin._change(count: index.sources.length);
      await _replace(pin, updated);
      return (pin: updated, index: index);
    } finally {
      _pending.remove(pin);
    }
  }
}
