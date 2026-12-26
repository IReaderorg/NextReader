import 'dart:async';
import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/protected_providers.dart' as secure;
import '../../../bridge/wire.dart' as wire;
import '../../../platform/engine_vault.dart';
import '../../../platform/validated_wifi.dart';
import '../domain/personal_sync.dart';

final class EnginePersonalSync
    implements PersonalSyncStore, SelectedRecoveryStore, BookmarkReviewStore {
  EnginePersonalSync({String? database}) : _db = EngineDatabase(database);

  final EngineDatabase _db;
  final _events = StreamController<PersonalSyncState>.broadcast();
  int _epoch = 0;

  @override
  Stream<PersonalSyncState> get changes => _events.stream;

  Future<T> _run<T>(
    String action,
    Future<T> Function(String db) command, {
    bool vault = false,
  }) async {
    try {
      final db = await _db.path;
      if (vault) await prepareCloudAccess(db);
      return await command(db);
    } on PersonalFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'personal.network' => PersonalIssue.network,
        'personal.invalid' => PersonalIssue.invalid,
        'personal.schema' => PersonalIssue.schema,
        'personal.limit' => PersonalIssue.limit,
        'personal.conflict' => PersonalIssue.conflict,
        'personal.account' => PersonalIssue.account,
        'personal.changed' => PersonalIssue.changed,
        'personal.cancelled' => PersonalIssue.cancelled,
        'personal.uncertain' => PersonalIssue.uncertain,
        'cloud.busy' => PersonalIssue.busy,
        _ => PersonalIssue.storage,
      };
      Error.throwWithStackTrace(PersonalFailure(issue, action), stack);
    }
  }

  Future<PersonalSyncState> _state(
    String action,
    Future<wire.PersonalStatus> Function(String db) command, {
    bool notify = true,
    bool vault = true,
    int? previous,
  }) async {
    final view = await _run(action, command, vault: vault);
    final raw = view.selection;
    final snapshot = view.reader;
    final state = PersonalSyncState(
      revision: view.revision,
      provider: PersonalProvider.values.byName(view.provider.name),
      destination: view.url,
      supabaseUrl: view.supabaseUrl,
      webDavUrl: view.webDavUrl,
      hasDrive: view.hasDrive,
      connected: view.connected,
      sharedSignIn: view.sharedSignIn,
      content: SyncContent(
        books: raw.books,
        chapters: raw.chapters,
        content: raw.content,
        progress: raw.progress,
        tracking: raw.tracking,
        reader: raw.reader,
        launch: raw.launch,
        changes: raw.changes,
        wifi: raw.wifi,
      ),
      applied: view.applied,
      bookmarkConflicts: view.bookmarkConflicts ?? 0,
      pending: view.pending,
      lastSynced: view.lastSyncedMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(view.lastSyncedMs)
          : null,
      reader: snapshot == null
          ? null
          : (
              size: snapshot.fontSize,
              lineHeight: snapshot.lineHeight,
              gap: snapshot.paragraphDistance,
              indent: snapshot.paragraphIndent,
              immersive: snapshot.immersiveMode,
            ),
    );
    if (notify && !_events.isClosed && previous != state.revision) {
      _events.add(state);
    }
    return state;
  }

  @override
  Future<PersonalSyncState> load() => _state(
    'load',
    (db) async {
      final initial = await api.personalSyncStatus(db: db);
      final needsVault =
          initial.provider == wire.PersonalProvider.drive && initial.hasDrive ||
          initial.provider == wire.PersonalProvider.supabase &&
              initial.sharedSignIn;
      if (!initial.connected && needsVault) {
        await prepareCloudAccess(db);
        return api.personalSyncStatus(db: db);
      }
      return initial;
    },
    vault: false,
    notify: false,
  );

  @override
  Future<String> setupSql() => _run('schema', (_) => api.personalSyncSchema());

  @override
  Future<PersonalSyncState> save(
    int revision, {
    String url = '',
    String key = '',
    String? config,
  }) => _state(
    'save',
    (db) => api.personalSyncConfigure(
      db: db,
      revision: revision,
      url: url,
      key: key,
      configText: config,
    ),
    vault: false,
  );

  @override
  Future<String> export(int revision) => _run(
    'export',
    (db) => api.personalSyncExport(db: db, revision: revision),
  );

  @override
  Future<void> probe(int revision, String url, String? key) => _run(
    'probe',
    (db) =>
        api.personalSyncProbe(db: db, revision: revision, url: url, key: key),
  );

  @override
  Future<PersonalSyncState> link(int revision, String url) => _state(
    'link',
    (db) => api.personalSyncLink(db: db, revision: revision, approvedUrl: url),
  );

  @override
  Future<PersonalSyncState> signIn(
    PersonalSyncState current,
    String email,
    String password,
  ) => _state(
    'signIn',
    (db) => api.personalSyncSignIn(
      db: db,
      revision: current.revision,
      approvedUrl: current.supabaseUrl,
      login: wire.CommunityLogin(
        email: email,
        password: password,
        username: '',
      ),
    ),
  );

  @override
  Future<PersonalSyncState> activate(int revision, PersonalProvider provider) =>
      _state(
        'activate',
        (db) => api.personalSyncActivate(
          db: db,
          revision: revision,
          provider: wire.PersonalProvider.values.byName(provider.name),
        ),
        vault: provider != PersonalProvider.disabled,
      );

  @override
  Future<String> davDestination(String folder) =>
      _run('address', (_) => secure.personalSyncWebDavUrl(folder: folder));

  @override
  Future<PersonalSyncState> configureDav(
    int revision,
    String url,
    String username,
    String password,
  ) => _state(
    'webDav',
    (db) => secure.personalSyncWebDav(
      db: db,
      revision: revision,
      url: url,
      username: username,
      password: password,
    ),
  );

  @override
  Future<PersonalSyncState> disconnect(int revision, {required bool clear}) =>
      _state(
        'disconnect',
        (db) => api.personalSyncDisconnect(
          db: db,
          revision: revision,
          clear: clear,
        ),
        vault: false,
      );

  @override
  Future<PersonalSyncState> select(
    PersonalSyncState current,
    SyncContent content,
  ) => _state(
    'select',
    (db) => api.personalSyncSelect(
      db: db,
      revision: current.revision,
      approvedUrl: current.destination,
      selection: wire.PersonalSelection(
        books: content.books,
        chapters: content.chapters,
        content: content.content,
        progress: content.progress,
        tracking: content.tracking,
        reader: content.reader,
        launch: content.launch,
        changes: content.changes,
        wifi: content.wifi,
      ),
    ),
    vault: content.automatic,
  );

  @override
  Future<PersonalSyncState> sync(
    PersonalSyncState current,
    SyncTrigger trigger,
    ReaderSnapshot? reader,
  ) {
    final request = _epoch;
    return _state('sync', (db) async {
      if (current.content.tracking) await prepareTrackingAccess(db);
      final wifi =
          current.content.wifi &&
          trigger != SyncTrigger.manual &&
          await onValidatedWifi();
      if (request != _epoch) {
        throw const PersonalFailure(PersonalIssue.cancelled, 'sync');
      }
      return api.personalSyncRun(
        db: db,
        revision: current.revision,
        approvedUrl: current.destination,
        trigger: wire.PersonalTrigger.values.byName(trigger.name),
        wifi: wifi,
        reader: reader == null
            ? null
            : wire.PersonalReader(
                fontSize: reader.size,
                lineHeight: reader.lineHeight,
                paragraphDistance: reader.gap,
                paragraphIndent: reader.indent,
                immersiveMode: reader.immersive,
              ),
      );
    }, previous: current.revision);
  }

  void _requireBookmarkScope(
    PersonalSyncState current,
    int request,
    String action, {
    String? previewId,
  }) {
    if (request != _epoch) {
      throw PersonalFailure(PersonalIssue.cancelled, action);
    }
    if (!current.connected ||
        current.provider == PersonalProvider.disabled ||
        !current.content.chapters ||
        previewId != null && previewId.isEmpty) {
      throw PersonalFailure(PersonalIssue.changed, action);
    }
  }

  @override
  Future<BookmarkReview?> reviewBookmarks(
    PersonalSyncState current, {
    required int offset,
  }) {
    const action = 'reviewBookmarks';
    final request = _epoch;
    return _run<BookmarkReview?>(action, (db) async {
      _requireBookmarkScope(current, request, action);
      if (offset < 0 || offset > 0xffffffff) {
        throw const PersonalFailure(PersonalIssue.invalid, action);
      }
      final result = await api.personalSyncReviewBookmarks(
        db: db,
        revision: current.revision,
        approvedUrl: current.destination,
        offset: offset,
      );
      _requireBookmarkScope(current, request, action);
      if (result == null) return null;
      if (result.choices.length > 100) {
        throw const PersonalFailure(PersonalIssue.limit, action);
      }
      return (
        previewId: result.previewId,
        total: result.total,
        choices: List<BookmarkDifference>.unmodifiable(
          result.choices.map(
            (row) => (
              slot: row.slot,
              book: row.book,
              chapter: row.chapter,
              number: row.number,
              local: row.local,
              remote: row.remote,
            ),
          ),
        ),
      );
    }, vault: true);
  }

  @override
  Future<PersonalSyncState> resolveBookmarks(
    PersonalSyncState current, {
    required String previewId,
    required List<int> keep,
    required List<int> remove,
  }) {
    const action = 'resolveBookmarks';
    final request = _epoch;
    // Freeze the selection before opening the vault. Uint32List would
    // otherwise silently wrap invalid slots to other choices.
    if (keep.followedBy(remove).any((slot) => slot < 0 || slot > 0xffffffff)) {
      throw const PersonalFailure(PersonalIssue.invalid, action);
    }
    final kept = Uint32List.fromList(keep);
    final removed = Uint32List.fromList(remove);
    return _state(action, (db) {
      _requireBookmarkScope(current, request, action, previewId: previewId);
      return api.personalSyncResolveBookmarks(
        db: db,
        revision: current.revision,
        approvedUrl: current.destination,
        previewId: previewId,
        keep: kept,
        remove: removed,
      );
    }, previous: current.revision);
  }

  PersonalRecovery _recoveryView(wire.PersonalRecovery result) => (
    added: result.added,
    pending: result.pending,
    duplicates: result.duplicates,
    unavailable: result.unavailable,
    titles: List<String>.unmodifiable(result.titles.take(8)),
    previewId: result.previewId,
  );

  Future<T> _recovery<T>(
    PersonalSyncState current,
    String? previewId,
    Future<T> Function(String) action,
  ) {
    final request = _epoch;
    return _run('recover', (db) async {
      if (request != _epoch) {
        throw const PersonalFailure(PersonalIssue.cancelled, 'recover');
      }
      if (!current.connected ||
          current.provider == PersonalProvider.disabled ||
          !current.content.books ||
          previewId != null && previewId.isEmpty) {
        throw const PersonalFailure(PersonalIssue.changed, 'recover');
      }
      return action(db);
    }, vault: true);
  }

  @override
  Future<PersonalRecovery> recoverMissing(
    PersonalSyncState current, {
    String? previewId,
  }) => _recovery(current, previewId, (db) async {
    return _recoveryView(
      await api.personalSyncRecover(
        db: db,
        revision: current.revision,
        approvedUrl: current.destination,
        previewId: previewId,
      ),
    );
  });

  @override
  Future<PersonalRecoveryOptions?> recoveryOptions(PersonalSyncState current) =>
      _recovery(current, null, (db) async {
        final result = await api.personalSyncRecoveryOptions(
          db: db,
          revision: current.revision,
          approvedUrl: current.destination,
        );
        if (result == null) return null;
        return (
          preview: _recoveryView(result.preview),
          choices: List<PersonalRecoveryBook>.unmodifiable(
            result.choices.map(
              (book) => (
                slot: book.slot,
                title: book.title,
                author: book.author,
                chapters: book.chapters,
                downloaded: book.downloaded,
              ),
            ),
          ),
        );
      });

  @override
  Future<PersonalRecovery> recoverSelected(
    PersonalSyncState current, {
    required String previewId,
    required List<int> slots,
  }) {
    // Uint32List converts invalid integers by truncation. Reject them before
    // conversion so they cannot point at a different title.
    if (slots.isEmpty ||
        slots.length > 2000 ||
        slots.any((slot) => slot < 0 || slot >= 2000)) {
      throw const PersonalFailure(PersonalIssue.invalid, 'recover');
    }
    final selection = Uint32List.fromList(slots);
    return _recovery(current, previewId, (db) async {
      return _recoveryView(
        await api.personalSyncRecoverSelected(
          db: db,
          revision: current.revision,
          approvedUrl: current.destination,
          previewId: previewId,
          slots: selection,
        ),
      );
    });
  }

  @override
  Future<void> cancel() async {
    _epoch++;
    try {
      await _run('cancel', (db) => api.personalSyncCancel(db: db));
    } on PersonalFailure {
      // The vault or library can already be closed.
    }
  }

  @override
  void dispose() {
    _epoch++;
    unawaited(_events.close());
  }
}
