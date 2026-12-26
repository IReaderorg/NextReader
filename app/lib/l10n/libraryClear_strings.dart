part of 'app_strings.dart';

extension LibraryClearStrings on AppStrings {
  String get libraryClearTitle =>
      _text('libraryClear.title', 'Clear all books');
  String get libraryClearDanger => _text(
    'libraryClear.danger',
    'These actions can permanently remove data. Review each one before confirming.',
  );
  String get libraryClearHint => _text(
    'libraryClear.hint',
    'Requires a matching full backup, including covers and archived books.',
  );
  String get libraryClearExport => _text(
    'libraryClear.export',
    'First save a full .nrb backup to a private location. It contains unencrypted books and personal reading data. You must select that file again for comparison before clearing anything.',
  );
  String get libraryClearSave => _text('libraryClear.save', 'Save full backup');
  String get libraryClearChoose =>
      _text('libraryClear.choose', 'Select saved backup');
  String get libraryClearPick => _text(
    'libraryClear.pick',
    'Choose the .nrb file you just saved. The app will compare it with your current library and show what would be removed.',
  );
  String get libraryClearWeb => _text(
    'libraryClear.web',
    'Choose the .nrb file you just saved. Your browser will send this unencrypted file to the connected Omnira server for comparison and again if you confirm clearing. Continue only if you trust this server.',
  );
  String libraryClearCounts(int books, int archived, int chapters) => _text(
    'libraryClear.counts',
    'Books: {0}\nArchived books included: {1}\nChapters: {2}',
    [formatNumber(books), formatNumber(archived), formatNumber(chapters)],
  );
  String get libraryClearRemove => _text(
    'libraryClear.remove',
    'Permanently remove all books, including archived books, chapters and saved copies, plus linked history, progress, notes, annotations, bookmarks, reviews, translations, pins and category assignments. This also deletes each book’s update and image layout settings. The backup cannot restore them.',
  );
  String get libraryClearKeep => _text(
    'libraryClear.keep',
    'Categories, general app settings, credentials, accounts, independent quotes and separate statistics stay in place. Approval stops scheduled backups on Android. There is no undo.',
  );
  String get libraryClearPhrase => _text('libraryClear.phrase', 'CLEAR BOOKS');
  String libraryClearType(String phrase) =>
      _text('libraryClear.type', 'Type “{0}” to confirm.', [phrase]);
  String libraryClearDone(int books) => _text(
    'libraryClear.done',
    'Books cleared: {0}. Keep your backup private.',
    [formatNumber(books)],
  );
  String get libraryClearPrivate => _text(
    'libraryClear.private',
    'Unlock protected content and leave private mode first.',
  );
  String get libraryClearChanged => _text(
    'libraryClear.changed',
    'The library or backup changed. Start over with a new full backup.',
  );
  String get libraryClearMismatch => _text(
    'libraryClear.mismatch',
    'Choose a valid full .nrb backup matching this library, including covers.',
  );
  String get libraryClearBusy => _text(
    'libraryClear.busy',
    'A tracker, library task or the database is busy. Wait until it finishes.',
  );
  String get libraryClearBlocked => _text(
    'libraryClear.blocked',
    'Clearing is blocked to protect your data. Check tracker links and account access, download or translation jobs, cloud queues, personal sync, automatic library updates, pending category choices and undo records for the shelf, categories or migration. Unresolved history or book data can also block clearing.',
  );
  String get libraryClearLimit => _text(
    'libraryClear.limit',
    'The backup or library exceeds the supported size for clearing.',
  );
  String get libraryClearFailed => _text(
    'libraryClear.failed',
    'Could not confirm the result. Unlock the app, check storage and review your library before trying again.',
  );
}
