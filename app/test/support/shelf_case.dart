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
  await mutations.changeShelfCategories(ids, [category], []);
  expect(await library.members(category), ids.toSet());
  await library.bookmark(ids[0], 0, true);
  final undo = (await mutations.markShelfRead(ids, true))!;
  expect((await library.contents(ids[0])).first.wasRead, isTrue);
  expect(await mutations.restoreShelfRead(undo), isTrue);
  expect(await mutations.restoreShelfRead(undo), isFalse);
  final stale = (await mutations.markShelfRead(ids, true))!;
  await library.markRead(ids[1], 0, false);
  expect(await mutations.restoreShelfRead(stale), isFalse);
  await mutations.unfileShelf([ids.first]);
  expect(await library.members(category), {ids.last});
  expect((await library.contents(ids.first)).first.bookmarked, isTrue);
}
