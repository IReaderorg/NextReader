import 'package:material_ui/material_ui.dart';

import '../../../settings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../reader/presentation/reader_page.dart';
import '../domain/library.dart';
import 'book_page.dart';

/// Both the shelf and a linked catalog use the saved reader, including its
/// availability checks, bookmarks and saved position for this chapter.
Future<void> openLibraryBook(
  BuildContext context, {
  required Book book,
  required LinkedLibrary library,
  required ReadingPreferences settings,
  int? chapter,
  bool Function()? stillCurrent,
}) async {
  if (chapter != null) {
    await openChapter(
      context,
      book: book,
      library: library,
      settings: settings,
      index: chapter,
      stillCurrent: stillCurrent,
    );
    return;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) =>
          BookPage(book: book, library: library, settings: settings),
    ),
  );
}
