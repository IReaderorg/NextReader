part of 'app_strings.dart';

extension NoteIndexStrings on AppStrings {
  String get noteIndexQuery =>
      _text('noteIndex.noteIndexQuery', 'Search notes and highlights');
  String get noteIndexNotesOnly =>
      _text('noteIndex.noteIndexNotesOnly', 'Notes only');
  String get noteIndexColor =>
      _text('noteIndex.noteIndexColor', 'Highlight color');
  String get noteIndexUpgrade => _text(
    'noteIndex.noteIndexUpgrade',
    'Update the server to search all notes and bookmarks.',
  );
  String get noteBookmarkEmpty => _text(
    'noteIndex.noteBookmarkEmpty',
    'No bookmarked chapters in this book.',
  );
  String get noteBookmarkFailed => _text(
    'noteIndex.noteBookmarkFailed',
    'Could not load bookmarks. Try again.',
  );
  String get noteBookmarkOnline =>
      _text('noteIndex.noteBookmarkOnline', 'Not saved offline');
}
