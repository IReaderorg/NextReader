import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/features/storage/storage_scope.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

const _connected = CloudSyncState(
  drive: CloudDrive(connected: true, hasAccessToken: true),
);

class _PeerReview extends Fake implements PeerStore {
  final applied = <List<String>>[];
  List<String> get titles => const ['Harbor', 'Hills', 'Forest'];

  @override
  Future<List<String>> addresses({String? address, bool save = false}) async =>
      const [];

  @override
  Future<LocalPreview> receive(
    String address,
    String code, {
    required bool approved,
  }) async {
    expect(approved, isTrue);
    expect(address, '192.0.2.9');
    expect(code, 'fixture');
    return (
      id: 'preview-1',
      skipped: 0,
      positions: [
        for (final (index, title) in titles.indexed)
          (
            id: 'change-$index',
            title: title,
            currentChapter: index,
            currentProgress: 0.25,
            currentTime: 1704067200000,
            incomingChapter: index,
            incomingProgress: 0.75,
            incomingTime: 1704153600000,
          ),
      ],
    );
  }

  @override
  Future<void> finish(String id, List<String> selected) async {
    expect(id, 'preview-1');
    applied.add(List.of(selected));
  }
}

class _StalePeerReview extends _PeerReview {
  int previews = 0;
  final attempts = <String>[];

  // The engine assigns IDs by row after sorting each new review.
  @override
  List<String> get titles =>
      previews == 0 ? const ['Harbor', 'Hills'] : const ['Hills', 'Harbor'];

  @override
  Future<LocalPreview> receive(
    String address,
    String code, {
    required bool approved,
  }) async {
    final source = await super.receive(address, code, approved: approved);
    previews++;
    return (id: 'preview-$previews', skipped: 0, positions: source.positions);
  }

  @override
  Future<void> finish(String id, List<String> selected) async {
    attempts.add(id);
    applied.add(List.of(selected));
    if (id == 'preview-1') throw PeerIssue.stale;
  }
}

class _LocalBackup extends PreviewLibrary {
  _LocalBackup(this.cloud);
  final CloudFixture cloud;
  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    if (!await approve(CloudFixture.report)) return null;
    cloud.state = const CloudSyncState(
      revision: 4,
      strategy: CloudStrategy.keepLocal,
    );
    return CloudFixture.report;
  }
}

Future<void> _show(
  WidgetTester tester,
  CloudFixture cloud, {
  VoidCallback? changed,
  PeerStore? peers,
  String language = 'en',
  double scale = 1,
}) async {
  final settings = peers == null
      ? SyncConfigFixture.connected()
      : SyncConfigFixture(state: const SyncConfig(wifiSyncEnabled: true));
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: SyncAndBackupPage(
        store: settings,
        cloudStore: cloud,
        peers: peers,
        focusWifi: peers != null,
        library: _LocalBackup(cloud),
        onChanged: changed,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      240,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Wi-Fi review includes a filtered selection and only applies it after approval',
    (tester) async {
      final peers = _PeerReview();
      var changed = 0;
      await _show(
        tester,
        CloudFixture(),
        peers: peers,
        changed: () => changed++,
      );
      final s = tester.element(find.byType(SyncAndBackupPage)).l10n;
      Future<void> enter(String label, String value) async {
        final field = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        if (label == s.peerCode) {
          expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        }
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
      }

      await enter(s.peerAddress, '192.0.2.9');
      await enter(s.peerCode, 'fixture');
      await _press(tester, find.text(s.connect));
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      await _press(tester, find.text('Harbor'));
      await enter(s.comparisonQuery, 'Hills');
      expect(find.text('Harbor'), findsNothing);
      expect(find.widgetWithText(CheckboxListTile, 'Hills'), findsOneWidget);
      final review = find.text(s.recoveryReviewSelection);
      await _press(tester, review);
      final dialog = find.byType(Dialog);
      Finder reviewed(String label) =>
          find.descendant(of: dialog, matching: find.text(label));
      expect(reviewed('Harbor'), findsOneWidget);
      expect(reviewed(s.libraryCarePeerOutsideFilters), findsOneWidget);
      expect(reviewed('Hills'), findsNothing);
      await _press(tester, reviewed(s.cancel));
      expect(peers.applied, isEmpty);
      expect(changed, 0);
      await _press(tester, review);
      await _press(tester, find.text(s.peerSelected(s.formatNumber(1))));
      expect(peers.applied, [
        ['change-0'],
      ]);
      expect(changed, 1);
      expect(find.text(s.peerSaved), findsOneWidget);
    },
  );

  testWidgets(
    'stale Wi-Fi selection requires a fresh review before retrying one book',
    (tester) async {
      final peers = _StalePeerReview();
      var changed = 0;
      await _show(
        tester,
        CloudFixture(),
        peers: peers,
        changed: () => changed++,
      );
      final s = tester.element(find.byType(SyncAndBackupPage)).l10n;
      Future<void> enter(String label, String value) async {
        final field = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
      }

      await enter(s.peerAddress, '192.0.2.9');
      for (var attempt = 1; attempt <= 2; attempt++) {
        await enter(s.peerCode, 'fixture');
        await _press(tester, find.text(s.connect));
        expect(peers.previews, attempt - 1);
        await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
        expect(peers.previews, attempt);
        for (final title in ['Harbor', 'Hills']) {
          final tile = find.widgetWithText(CheckboxListTile, title);
          expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
        }
        await _press(tester, find.text('Harbor'));
        await _press(tester, find.text(s.recoveryReviewSelection));
        final dialog = find.byType(Dialog);
        Finder reviewed(String label) =>
            find.descendant(of: dialog, matching: find.text(label));
        expect(reviewed('Harbor'), findsOneWidget);
        expect(reviewed('Hills'), findsNothing);
        expect(peers.attempts, hasLength(attempt - 1));
        expect(changed, 0);
        await _press(tester, find.text(s.peerSelected(s.formatNumber(1))));
        expect(peers.attempts.last, 'preview-$attempt');
        expect(peers.applied.last, [attempt == 1 ? 'change-0' : 'change-1']);
        if (attempt == 1) {
          expect(changed, 0);
          expect(find.text(s.peerStale), findsOneWidget);
          expect(find.text(s.peerSaved), findsNothing);
          expect(find.text(s.recoveryReviewSelection), findsNothing);
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
        }
      }
      expect(peers.attempts, ['preview-1', 'preview-2']);
      expect(changed, 1);
      expect(find.text(s.peerSaved), findsOneWidget);
    },
  );

  testWidgets('returning from a local restore shows the new conflict policy', (
    tester,
  ) async {
    final cloud = CloudFixture();
    await _show(tester, cloud);
    await tester.tap(find.text('Backup and restore'));
    await tester.pumpAndSettle();
    await _press(tester, find.text('Restore Backup'));
    await _press(tester, find.text('Restore'));
    await tester.tap(find.text('Sync & Cloud Backup'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Keep local'))
          .selected,
      isTrue,
    );
  });

  testWidgets(
    'unbound legacy updates require a new snapshot or a confirmed reset',
    (tester) async {
      const legacy = CloudSyncState(
        queue: [CloudMutation(title: 'Legacy', chapter: 2, progress: .5)],
      );
      final cloud = CloudFixture(state: legacy);
      await _show(tester, cloud);
      final s = tester.element(find.byType(SyncAndBackupPage)).l10n;
      cloud.failure = const CloudException(CloudIssue.requeue);
      await _press(tester, find.byKey(const ValueKey('cloud-sync-queue')));
      expect(cloud.requested, 0);
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      expect(cloud.requested, 1);
      expect(find.textContaining('Queue a new snapshot'), findsOneWidget);
      expect(find.text('Reset sync queue'), findsOneWidget);
      expect(cloud.resetRevision, isNull);
      await _press(tester, find.text('Queue snapshot'));
      expect(cloud.state, same(legacy));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(
            [s.cloudQueueTotals(1, 0), s.libraryCareReplaceQueue].join('\n\n'),
          ),
        ),
        findsOneWidget,
      );
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      expect(cloud.state.queue.single.title, 'Redwood');
      expect(cloud.resetRevision, isNull);
      expect(cloud.requested, 1);
      expect(find.text('Reset sync queue'), findsNothing);
      expect(find.textContaining('1 queued'), findsOneWidget);
    },
  );

  testWidgets('library metadata consent leaves the optional manifest off', (
    tester,
  ) async {
    final cloud = CloudFixture();
    await _show(tester, cloud);
    await _press(tester, find.text('Sync library').first);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('reader.supabase.co'),
      ),
      findsOneWidget,
    );
    expect(cloud.manifests, isEmpty);
    await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
    expect(cloud.manifests, [false]);
    await _press(tester, find.text('Sync library').first);
    final dialog = tester.element(find.byType(AlertDialog));
    final option = find.widgetWithText(
      CheckboxListTile,
      dialog.l10n.cloudManifest,
    );
    expect(tester.widget<CheckboxListTile>(option).value, isFalse);
    await _press(tester, find.text(dialog.l10n.cloudManifest));
    expect(tester.widget<CheckboxListTile>(option).value, isTrue);
    await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
    expect(cloud.manifests, [false, true]);
  });

  testWidgets(
    'browser handoff consumes the existing loopback callback without exposing codes',
    (tester) async {
      final cloud = CloudFixture(
        state: const CloudSyncState(drive: CloudDrive(clientId: 'client-ui')),
      );
      await _show(tester, cloud);
      await _press(tester, find.text('Sign in with Google'));
      expect(cloud.browserOpened, isTrue);
      expect(find.textContaining('example.invalid'), findsNothing);
      await _press(tester, find.text('Finish connecting'));
      expect(cloud.callbackReceived, isFalse);
      await _press(tester, find.text('Continue'));
      expect(cloud.callbackReceived, isTrue);
      expect(find.text('Google Drive connected'), findsOneWidget);
      expect(find.text('Copy sign-in link'), findsNothing);
    },
  );

  testWidgets('mobile token handoff is masked in a narrow RTL layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cloud = CloudFixture()..supportsBrowserAuthorization = false;
    await _show(tester, cloud, language: 'ar', scale: 1.35);
    expect(find.text('تسجيل الدخول باستخدام Google'), findsNothing);
    await _press(
      tester,
      find.byKey(const ValueKey('google-connect-token-btn')),
    );
    final input = find.byKey(const ValueKey('google-access-token-input'));
    final field = find.descendant(of: input, matching: find.byType(TextField));
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(input, 'manual-test-value');
    final button = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    );
    await _press(tester, button);
    expect(cloud.tokenReceived, isTrue);
    expect(input, findsNothing);
    expect(find.textContaining('manual-test-value'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Drive upload approval cannot follow an account switch', (
    tester,
  ) async {
    final cloud = CloudFixture(state: _connected);
    await _show(tester, cloud);
    final upload = find.byKey(const ValueKey('drive-upload-nrb-btn'));
    await _press(tester, upload);
    cloud.state = const CloudSyncState(
      revision: 1,
      drive: CloudDrive(
        accountLabel: 'Second account',
        connected: true,
        hasAccessToken: true,
      ),
    );
    await _press(tester, find.text('Upload').last);
    expect(cloud.uploaded, 0);
    await _press(tester, upload);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('Second account'),
      ),
      findsOneWidget,
    );
    await _press(tester, find.text('Upload').last);
    expect(cloud.uploaded, 1);
    expect(cloud.uploadRevision, 1);
  });

  testWidgets('Drive upload, restore and delete require explicit approval', (
    tester,
  ) async {
    final cloud = CloudFixture(state: _connected);
    var changed = 0;
    await _show(tester, cloud, changed: () => changed++);
    await _press(tester, find.byKey(const ValueKey('drive-upload-nrb-btn')));
    expect(cloud.uploaded, 0);
    await _press(tester, find.text('Upload').last);
    expect(cloud.uploaded, 1);
    await _press(tester, find.byKey(const ValueKey('drive-list-nrb-btn')));
    expect(find.text(CloudFixture.file.name), findsOneWidget);
    final s = tester.element(find.byType(SyncAndBackupPage)).l10n;
    Future<void> preview() async {
      await _press(tester, find.text(s.backupPreview));
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining(CloudFixture.file.name),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining(CloudFixture.file.id),
        ),
        findsOneWidget,
      );
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      expect(find.text('Restore Google Drive backup?'), findsOneWidget);
      expect(find.textContaining('4 reading rules'), findsOneWidget);
      expect(cloud.applied, 0);
      expect(changed, 0);
    }

    await preview();
    await _press(tester, find.text('Cancel').last);
    expect(cloud.discarded, 1);
    expect(changed, 0);
    await preview();
    await _press(tester, find.text('Restore').last);
    expect(cloud.applied, 1);
    expect(changed, 1);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Keep remote'))
          .selected,
      isTrue,
    );
    // Applying a restore changes the revision and invalidates the old listing.
    expect(find.byTooltip('Delete backup'), findsNothing);
    await _press(tester, find.byKey(const ValueKey('drive-list-nrb-btn')));
    expect(find.text(CloudFixture.file.name), findsOneWidget);
    await _press(tester, find.byTooltip('Delete backup'));
    expect(cloud.deleted, isFalse);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining(s.libraryCareDriveOnlyCopy),
      ),
      findsOneWidget,
    );
    await _press(tester, find.text('Delete').last);
    expect(cloud.deleted, isTrue);
    expect(find.text(CloudFixture.file.name), findsNothing);
  });

  testWidgets('a transfer can be cancelled while waiting for Rust', (
    tester,
  ) async {
    final cloud = CloudFixture(state: _connected)..pauseUpload = true;
    await _show(tester, cloud);
    await _press(tester, find.byKey(const ValueKey('drive-upload-nrb-btn')));
    await tester.tap(find.text('Upload').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    final cancel = find.byKey(const ValueKey('drive-transfer-cancel'));
    await tester.ensureVisible(cancel);
    await tester.pump();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(cloud.cancelled, 1);
    expect(cancel, findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'new positions stay local until consent and raw errors stay private',
    (tester) async {
      final cloud = CloudFixture();
      await _show(tester, cloud);
      await _press(tester, find.text('Queue snapshot'));
      expect(find.textContaining('Redwood'), findsWidgets);
      expect(cloud.requested, 0);
      await _press(tester, find.byKey(const ValueKey('cloud-sync-queue')));
      expect(find.textContaining('reading positions'), findsWidgets);
      await _press(tester, find.text('Cancel').last);
      expect(cloud.requested, 0);
      await _press(tester, find.byKey(const ValueKey('cloud-sync-queue')));
      cloud.failure = StateError('example-key + raw provider error');
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      expect(cloud.requested, 1);
      expect(find.textContaining('raw provider'), findsNothing);
      expect(find.textContaining('Could not complete'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a corrupted queue can only be reset after an explicit, revision-bound approval',
    (tester) async {
      final cloud = CloudFixture()
        ..failure = const CloudException(CloudIssue.storage);
      await _show(tester, cloud);
      await _press(tester, find.text('Reset sync queue'));
      expect(
        find.textContaining('trusted devices and sign-in'),
        findsOneWidget,
      );
      await _press(tester, find.text('Cancel').last);
      expect(cloud.resetRevision, isNull);
      await _press(tester, find.text('Reset sync queue'));
      await _press(tester, find.byKey(const ValueKey('cloud-confirm')));
      expect(cloud.resetRevision, 17);
      expect(find.text('Queue snapshot'), findsOneWidget);
    },
  );

  testWidgets(
    'localized cloud errors keep WiFi settings usable and retry reloads',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final cloud = CloudFixture()
        ..failure = const CloudException(CloudIssue.storage);
      await _show(tester, cloud, language: 'es');
      expect(find.text('Sincronización y copia en la nube'), findsOneWidget);
      await tester.tap(find.text('Sincronización WiFi'));
      await tester.pumpAndSettle();
      await _press(tester, find.text('Activar el acceso por WiFi local'));
      await tester.tap(find.text('Sincronización y copia en la nube'));
      await tester.pumpAndSettle();
      final retry = find.byKey(const ValueKey('cloud-retry'));
      cloud.failure = null;
      await _press(tester, retry);
      expect(retry, findsNothing);
      expect(find.text('Añadir a la cola'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
