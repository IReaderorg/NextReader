/// A shared visible-order selection. Book IDs and chapter indices remain
/// stable as their lists are filtered or reordered.
base class ShelfSelection {
  final indices = <int>{};
  Set<int> get ids => Set.unmodifiable(indices);
  int get count => indices.length;
  bool contains(int id) => indices.contains(id);
  bool get active => indices.isNotEmpty;
  void clear() => indices.clear();
  void toggle(int id) {
    if (!indices.add(id)) indices.remove(id);
  }

  void all(Iterable<int> visible) {
    final snapshot = visible.toSet();
    indices
      ..clear()
      ..addAll(snapshot);
  }

  void invert(Iterable<int> visible) =>
      all(visible.where((id) => !indices.contains(id)));
  void restrict(Iterable<int> visible) => indices.retainAll(visible);
  void between(List<int> visible) {
    final start = visible.indexWhere(indices.contains);
    final end = visible.lastIndexWhere(indices.contains);
    if (start >= 0 && end > start) all(visible.sublist(start, end + 1));
  }
}
