import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../../design/chapter_body.dart';
import '../../../../design/controls.dart';
import '../../../../design/theme.dart';
import '../../../../design/motion.dart';
import '../../../translation/translation.dart' show showChapterTranslation;
import '../../../../l10n/app_strings.dart';
import '../../../library/domain/library.dart'
    show ChapterLookup, LibraryRepository;
import '../../../library/domain/notebook.dart';
import '../../../security/security_controller.dart' show SecurityScope;
import '../../../translation/domain/saved_translation.dart'
    show SavedTranslationIndexIssue;
import '../../domain/reader_options.dart' show ReadingMode;
import '../reader_navigation.dart' show ReaderTouchSurface;
import 'anchors.dart';

export 'anchors.dart' show NotebookTarget;

part 'body.dart';
part 'chapter_find.dart';
part 'editor.dart';
part 'export.dart';
part 'page.dart';
part 'result_preview.dart';

// Both callers turn a bookmark into a chapter number. Check its identity
// while the result still carries the title shown in the notebook.
Future<NotebookTarget?> _resolveNotebookSelection(
  BuildContext context,
  Notebook notebook,
  int bookId,
  NotebookTarget result,
  bool Function() current,
) async {
  if (!result.isBookmark || notebook is! LibraryRepository) return result;
  try {
    final row = result.bookId == bookId
        ? await notebook.headingAt(bookId, result.index)
        : null;
    if (!context.mounted ||
        !current() ||
        ModalRoute.isCurrentOf(context) == false) {
      return null;
    }
    if (row != null && row.bookmarked && row.title == result.title) {
      return result;
    }
    notify(context, context.l10n.readingFlowBookmarkChanged);
  } catch (_) {
    if (context.mounted &&
        current() &&
        ModalRoute.isCurrentOf(context) != false) {
      notify(context, context.l10n.noteBookmarkFailed);
    }
  }
  return null;
}

enum _NoteIssue {
  load,
  bookmarks,
  upgrade,
  query,
  search,
  copy,
  length,
  insert,
  edit;

  String message(AppStrings labels) => switch (this) {
    _NoteIssue.load => labels.noteLoadFailed,
    _NoteIssue.bookmarks => labels.noteBookmarkFailed,
    _NoteIssue.upgrade => labels.noteIndexUpgrade,
    _NoteIssue.query => labels.noteQueryLength,
    _NoteIssue.search => labels.noteSearchFailed,
    _NoteIssue.copy => labels.noteCopyFailed,
    _NoteIssue.length => labels.noteTooLong,
    _NoteIssue.insert => labels.noteSaveFailed,
    _NoteIssue.edit => labels.noteEditFailed,
  };
}

final _changes =
    ValueNotifier<({int bookId, int index, int noteId, int revision})>((
      bookId: -1,
      index: -1,
      noteId: -1,
      revision: 0,
    ));

void _changed(Note note) {
  _changes.value = (
    bookId: note.bookId,
    index: note.index,
    noteId: note.id,
    revision: _changes.value.revision + 1,
  );
}

bool _within(String value, int bytes) =>
    value.length <= bytes &&
    !value.contains('\u0000') &&
    utf8.encode(value).length <= bytes;
