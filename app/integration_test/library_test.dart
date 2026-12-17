import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nextreader/bridge/native_library.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native import survives reopening and removal of the original', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-test-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}/library.sqlite3';
    final library = NativeLibrary(database: db);
    final source = File('${dir.path}/Tide.txt');
    await source.writeAsString(
      'Chapter 1\nThe first tide.\nChapter 2\nThe second tide.',
    );
    expect(await library.books(), isEmpty);
    final book = await library.importPath(source.path);
    await source.delete();
    await library.position(book.id, 1, .5);
    await library.bookmark(book.id, 1, true);
    final reopened = NativeLibrary(database: db);
    expect((await reopened.books()).single.progress, .5);
    expect((await reopened.contents(book.id)).last.bookmarked, isTrue);
    expect((await reopened.read(book.id, 1)).text, 'The second tide.');
  });
}
