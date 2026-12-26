enum PersonalProvider { disabled, supabase, drive, webDav }

enum SyncTrigger { manual, launch, change }

enum PersonalIssue {
  invalid,
  storage,
  network,
  schema,
  limit,
  changed,
  account,
  conflict,
  busy,
  cancelled,
  uncertain,
}

final class PersonalFailure implements Exception {
  const PersonalFailure(this.issue, this.operation);
  final PersonalIssue issue;
  final String operation;
}

typedef ReaderSnapshot = ({
  int size,
  int lineHeight,
  int gap,
  int indent,
  bool immersive,
});

final class SyncContent {
  const SyncContent({
    required this.books,
    required this.chapters,
    required this.content,
    required this.progress,
    required this.tracking,
    required this.reader,
    required this.launch,
    required this.changes,
    required this.wifi,
  });
  final bool books, chapters, content, progress, tracking, reader;
  final bool launch, changes, wifi;
  bool get automatic => launch || changes;

  SyncContent copyWith({
    bool? books,
    bool? chapters,
    bool? content,
    bool? progress,
    bool? tracking,
    bool? reader,
    bool? launch,
    bool? changes,
    bool? wifi,
  }) => SyncContent(
    books: books ?? this.books,
    chapters: chapters ?? this.chapters,
    content: chapters == false ? false : content ?? this.content,
    progress: progress ?? this.progress,
    tracking: tracking ?? this.tracking,
    reader: reader ?? this.reader,
    launch: launch ?? this.launch,
    changes: changes ?? this.changes,
    wifi: wifi ?? this.wifi,
  );
}

final class PersonalSyncState {
  const PersonalSyncState({
    required this.revision,
    required this.provider,
    required this.destination,
    required this.supabaseUrl,
    required this.webDavUrl,
    required this.hasDrive,
    required this.connected,
    required this.sharedSignIn,
    required this.content,
    required this.lastSynced,
    required this.applied,
    this.bookmarkConflicts = 0,
    required this.pending,
    required this.reader,
  });
  final int revision;
  final PersonalProvider provider;
  final String destination, supabaseUrl, webDavUrl;
  final bool hasDrive, connected, sharedSignIn;
  final SyncContent content;
  final DateTime? lastSynced;
  final int applied;
  final int bookmarkConflicts;
  final bool pending;
  final ReaderSnapshot? reader;
}

typedef BookmarkDifference = ({
  int slot,
  String book,
  String chapter,
  int number,
  bool local,
  bool remote,
});

typedef BookmarkReview = ({
  String previewId,
  int total,
  List<BookmarkDifference> choices,
});

abstract interface class BookmarkReviewStore {
  /// Older hosts can lack review support. Each slot belongs to one preview.
  Future<BookmarkReview?> reviewBookmarks(
    PersonalSyncState current, {
    required int offset,
  });
  Future<PersonalSyncState> resolveBookmarks(
    PersonalSyncState current, {
    required String previewId,
    required List<int> keep,
    required List<int> remove,
  });
}

typedef PersonalRecovery = ({
  int added,
  int pending,
  int duplicates,
  int unavailable,
  List<String> titles,
  String previewId,
});

/// Read-only preview unless the exact preview token is supplied.
abstract interface class RecoveryStore {
  Future<PersonalRecovery> recoverMissing(
    PersonalSyncState current, {
    String? previewId,
  });
}

/// Slot numbers are scoped to one approved preview and have no meaning
/// outside that review. The provider's identifiers never enter the view.
typedef PersonalRecoveryBook = ({
  int slot,
  String title,
  String author,
  int chapters,
  int downloaded,
});

typedef PersonalRecoveryOptions = ({
  PersonalRecovery preview,
  List<PersonalRecoveryBook> choices,
});

abstract interface class SelectedRecoveryStore implements RecoveryStore {
  /// Only a legacy server can return null. Offer a separate full review
  /// there, never broaden a specific selection on apply.
  Future<PersonalRecoveryOptions?> recoveryOptions(PersonalSyncState current);
  Future<PersonalRecovery> recoverSelected(
    PersonalSyncState current, {
    required String previewId,
    required List<int> slots,
  });
}

abstract interface class PersonalSyncStore {
  Stream<PersonalSyncState> get changes;
  Future<PersonalSyncState> load();
  Future<String> setupSql();
  Future<PersonalSyncState> save(
    int revision, {
    String url = '',
    String key = '',
    String? config,
  });
  Future<String> export(int revision);
  Future<void> probe(int revision, String url, String? key);
  Future<PersonalSyncState> link(int revision, String url);
  Future<PersonalSyncState> signIn(
    PersonalSyncState current,
    String email,
    String password,
  );
  Future<PersonalSyncState> activate(int revision, PersonalProvider provider);
  Future<String> davDestination(String folder);
  Future<PersonalSyncState> configureDav(
    int revision,
    String url,
    String username,
    String password,
  );
  Future<PersonalSyncState> disconnect(int revision, {required bool clear});
  Future<PersonalSyncState> select(
    PersonalSyncState current,
    SyncContent content,
  );
  Future<PersonalSyncState> sync(
    PersonalSyncState current,
    SyncTrigger trigger,
    ReaderSnapshot? reader,
  );
  Future<void> cancel();
  void dispose();
}
