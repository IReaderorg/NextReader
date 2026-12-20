part of 'preview.dart';

mixin _PreviewShelf implements ShelfMutations {
  Map<int, List<Chapter>> get _text;
  void _update(int id, {bool? favorite});
  final _read = <(int, int)>{};
  final _collections = <int, Collection>{};
  final _members = <int, Set<int>>{};
  int _serial = 0;
  int _filingVersion = 0;

  String _filingRevision(bool unfile) => 'preview-$_filingVersion-$unfile';

  void _checkFiling(String revision, bool unfile) {
    if (revision != _filingRevision(unfile)) throw const StaleShelf();
  }

  Set<(int, int)> _delta = {};
  bool _prior = false;

  void _books(List<int> ids) {
    if (ids.isEmpty ||
        ids.toSet().length != ids.length ||
        !ids.every(_text.containsKey)) {
      throw StateError('Refresh your selection.');
    }
  }

  void _readFlag((int, int) key, bool value) {
    final changed = value ? _read.add(key) : _read.remove(key);
    if (changed && _delta.contains(key)) _delta = {};
  }

  void _updateFlags(Set<(int, int)> keys, bool read) {
    if (read) {
      _read.addAll(keys);
    } else {
      _read.removeAll(keys);
    }
    for (final id in keys.map((key) => key.$1).toSet()) {
      _update(id);
    }
  }

  @override
  Future<String?> markShelfRead(List<int> bookIds, bool read) async {
    _books(bookIds);
    final diff = {
      for (final id in bookIds)
        for (var i = 0; i < _text[id]!.length; i++)
          if (_read.contains((id, i)) != read) (id, i),
    };
    if (diff.isEmpty) return null;
    _prior = !read;
    _delta = diff;
    _updateFlags(diff, read);
    return (++_serial).toString();
  }

  @override
  Future<bool> restoreShelfRead(String undo) async {
    if (undo != _serial.toString() || _delta.isEmpty) return false;
    _updateFlags(_delta, _prior);
    _delta = {};
    return true;
  }

  @override
  Future<void> changeShelfCategories(
    List<int> bookIds,
    List<int> added,
    List<int> removed, {
    required String revision,
  }) async {
    _checkFiling(revision, false);
    _books(bookIds);
    final categories = {...added, ...removed};
    if (categories.length != added.length + removed.length ||
        !categories.every(_collections.containsKey)) {
      throw StateError('Refresh your categories.');
    }
    _filingVersion++;
    for (final id in added) {
      _members.putIfAbsent(id, () => {}).addAll(bookIds);
    }
    for (final id in removed) {
      _members[id]?.removeAll(bookIds);
    }
  }

  @override
  Future<void> unfileShelf(
    List<int> bookIds, {
    required String revision,
  }) async {
    _checkFiling(revision, true);
    _books(bookIds);
    _filingVersion++;
    for (final items in _members.values) {
      items.removeAll(bookIds);
    }
    for (final id in bookIds) {
      _update(id, favorite: false);
    }
  }
}
