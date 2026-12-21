import 'source.dart';
import 'use_cases.dart';

/// One active query and one request per page. A source may ignore the page
/// number or finish after the user has already selected another listing.
final class BrowseFeed {
  BrowseFeed(
    List<Source> sources,
    this._find, {
    this.authorized,
    this.searchOnly = false,
  }) : sources = List.unmodifiable(sources),
       _order = !searchOnly && sources.length == 1
           ? sources.first.orders.firstOrNull
           : null;

  final List<Source> sources;
  final bool searchOnly;
  final FindBooks _find;
  final bool Function(Source)? authorized;
  final _matches = <BookMatch>[];
  final _bySource = <String, List<BookMatch>>{};
  List<BookMatch> forSource(String? id) =>
      id == null ? _matches : (_bySource[id] ?? const <BookMatch>[]);
  final _seen = <(String, Uri)>{};
  SourceOrder? _order;
  Map<String, String> _filters = const {};
  String _query = '';
  int _generation = 0, _next = 1;
  bool _closed = false, _loading = false;
  late List<Source> _active = sources;
  List<SourceProblem> _errors = const [];

  List<BookMatch> get matches => _matches;
  List<SourceProblem> get errors => _errors;
  bool get more => _active.isNotEmpty && !_closed;
  bool get loading => _loading;
  String get query => _query;
  Map<String, String> get filters => _filters;
  SourceOrder? get order => _order;
  bool get canBrowse =>
      !searchOnly && sources.length == 1 && sources.first.canBrowse;
  bool get waitingForQuery => !canBrowse && _query.isEmpty;

  Future<void> restart({
    String query = '',
    SourceOrder? order,
    Map<String, String>? filters,
  }) {
    if (_closed) return Future.value();
    _generation++;
    _query = query.trim();
    if (filters != null) _filters = Map.unmodifiable(filters);
    if (order != null) _order = order;
    _matches.clear();
    _bySource.clear();
    _seen.clear();
    _errors = const [];
    _next = 1;
    _active = sources;
    _loading = false;
    return load();
  }

  Future<void> load() async {
    if (!more || _loading || waitingForQuery) return;
    _loading = true;
    _errors = const [];
    final request = _generation;
    bool obsolete() => _closed || request != _generation;
    try {
      final result = await _find(
        _active,
        _query,
        _next,
        cancelled: obsolete,
        order: _order,
        filters: _filters,
        authorized: authorized,
      );
      if (obsolete()) return;
      final added = <String>{};
      for (final match in result.matches) {
        if (_seen.add((match.source.id, match.book.url))) {
          _matches.add(match);
          if (sources.length > 1) {
            (_bySource[match.source.id] ??= []).add(match);
          }
          added.add(match.source.id);
        }
      }
      _errors = result.errors;
      if (added.isNotEmpty || _errors.isEmpty) {
        _active = [
          for (final source in _active)
            if (added.contains(source.id) &&
                result.nextSources.contains(source.id))
              source,
        ];
        _next++;
      }
    } finally {
      if (!obsolete()) _loading = false;
    }
  }

  void close() {
    _closed = true;
    _generation++;
  }
}
