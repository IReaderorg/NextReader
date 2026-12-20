import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_mutations.dart';

Future<void> verifyShelf(
  LibraryRepository library,
  ShelfMutations mutations,
) async {
  final entries = await library.books();
  final ids = entries.take(2).map((book) => book.id).toList();
  expect(ids, hasLength(2));
  final category = await library.createCollection('Summer');
  final review = await library.reviewShelfFiling(ids);
  await mutations.changeShelfCategories(
    ids,
    [category],
    [],
    revision: review.revision,
  );
  expect(await library.members(category), ids.toSet());
  await library.bookmark(ids[0], 0, true);
  final undo = (await mutations.markShelfRead(ids, true))!;
  expect((await library.contents(ids[0])).first.wasRead, isTrue);
  expect(await mutations.restoreShelfRead(undo), isTrue);
  expect(await mutations.restoreShelfRead(undo), isFalse);
  final stale = (await mutations.markShelfRead(ids, true))!;
  await library.markRead(ids[1], 0, false);
  expect(await mutations.restoreShelfRead(stale), isFalse);
  final removal = await library.reviewShelfFiling([ids.first], unfile: true);
  await mutations.unfileShelf([ids.first], revision: removal.revision);
  expect(await library.members(category), {ids.last});
  expect((await library.contents(ids.first)).first.bookmarked, isTrue);
}
