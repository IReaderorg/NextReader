import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_mutations.dart';

class Writes implements ShelfMutations {
  final writes = <List<List<int>>>[];
  @override
  Future<void> changeShelfCategories(
    List<int> ids,
    List<int> added,
    List<int> removed, {
    required String revision,
  }) async {
    expect(revision, 'reviewed');
    writes.add([ids, added, removed]);
  }

  @override
  Future<String?> markShelfRead(List<int> ids, bool read) async => null;
  @override
  Future<bool> restoreShelfRead(String undo) async => false;
  @override
  Future<void> unfileShelf(List<int> ids, {required String revision}) async {}
}

void main() {
  test('mixed categories cycle all, none, mixed and apply only the delta in one write', () async {
    final repo = Writes();
    final selected = {1, 2};
    final edits = ShelfCategoryEdits(selected, {10: 1, 11: 2, 12: 0});
    selected.clear();
    expect(edits.value(10), isNull);
    expect(edits.value(11), isTrue);
    expect(edits.value(12), isFalse);
    edits.toggle(10);
    expect(edits.value(10), isTrue);
    edits.toggle(10);
    expect(edits.value(10), isFalse);
    edits.toggle(10);
    expect(edits.value(10), isNull);
    expect(edits.changed, isFalse);
    await edits.apply(repo, revision: 'reviewed');
    expect(repo.writes, isEmpty);
    edits.toggle(11);
    edits.toggle(12);
    await edits.apply(repo, revision: 'reviewed');
    expect(repo.writes, [
      [
        [1, 2],
        [12],
        [11],
      ],
    ]);
  });
}
