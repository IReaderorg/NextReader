import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/navigation.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/backup_page.dart';
import 'package:omnira/features/library/presentation/backup_preview.dart';
import 'package:omnira/features/more/presentation/more_page.dart';
import 'package:omnira/features/storage/domain/destination.dart';
import 'package:omnira/features/storage/storage_scope.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

class ReviewLibrary extends PreviewLibrary {
  ReviewLibrary({
    this.issue,
    this.plan = const (
      added: 2,
      duplicates: 1,
      unavailable: 3,
      quotes: 12,
      reviews: 1,
      translations: 2,
      warnings: [
        (kind: BackupNoticeKind.categoryRules, count: 2),
        (kind: BackupNoticeKind.keepGoals, count: 0),
        (kind: BackupNoticeKind.missingOfflineText, count: 3),
      ],
    ),
  });

  Exception? issue;
  final BackupReport plan;
  int picks = 0;
  int writes = 0;
  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    picks++;
    if (!await approve(plan)) return null;
    if (issue case final failure?) throw failure;
    writes++;
    return plan;
  }
}

class _SlowRestore extends ReviewLibrary implements CancellableBackupRestore {
  final done = Completer<BackupReport?>();
  @override
  Future<BackupReport?> restoreWithProgress(
    Future<bool> Function(BackupReport) approve,
    void Function(RestoreProgress progress) report,
  ) {
    report((
      percent: 38,
      cancel: () async {
        done.complete(null);
        return true;
      },
    ));
    return done.future;
  }
}

class _FolderArchive extends Fake implements BackupRepository, BackupArchive {}

class _FolderDelivery extends Fake implements BackupDestination {
  int attempts = 0;
  @override
  bool get canChooseFolder => true;
  @override
  String get label => 'Carpeta';

  @override
  Future<void> write(
    BackupArchive archive, {
    bool Function()? stillApproved,
  }) async {
    if (++attempts == 1) {
      throw const BackupWriteUnconfirmed('private-provider-error');
    }
  }
}

Future<void> _reveal(WidgetTester tester, Type page, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find.descendant(
      of: find.byType(page),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.pumpAndSettle();
  expect(target, findsOneWidget);
}

void main() {
  testWidgets('a pending import can be cancelled in Spanish before approval', (
    tester,
  ) async {
    final library = _SlowRestore();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: BackupPage(
          library: library,
          onChanged: () => fail('Cancelled import'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(BackupPage)).l10n;
    await _reveal(tester, BackupPage, find.text(s.backupImportLnReader));
    await tester.tap(find.text(s.backupImportLnReader));
    await tester.pump();
    expect(find.text(s.backupChecking), findsOneWidget);
    expect(find.text(s.readerProgressPercent(38)), findsOneWidget);
    await tester.tap(find.text(s.cancel));
    await tester.pumpAndSettle();
    expect(library.done.isCompleted, isTrue);
    expect(find.text(s.backupPreview), findsNothing);
    expect(find.text(s.backupChecking), findsNothing);
    expect(find.text(s.backupRestoreFailed), findsNothing);
  });

  testWidgets(
    'a provider with uncertain delivery waits for a deliberate retry',
    (tester) async {
      final delivery = _FolderDelivery();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: StorageScope(
            storage: delivery,
            child: BackupPage(library: _FolderArchive(), onChanged: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final messages = tester.element(find.byType(BackupPage)).l10n;
      final action = find.text(messages.createBackup);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(delivery.attempts, 1);
      expect(
        find.text(
          'No se pudo confirmar la copia de seguridad. Revisa la carpeta de destino antes de volver a intentarlo.',
        ),
        findsOneWidget,
      );
      expect(find.text(messages.backupSaveFailed), findsNothing);
      expect(find.text(messages.backupSaved), findsNothing);
      expect(find.textContaining('private-provider-error'), findsNothing);
      expect(find.text('Carpeta'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(delivery.attempts, 1);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(delivery.attempts, 2);
      expect(find.text(messages.backupSaved), findsOneWidget);
    },
  );

  testWidgets('disposing a restore in progress cancels its pending picker', (
    tester,
  ) async {
    final library = _SlowRestore();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: BackupPage(
          library: library,
          onChanged: () => fail('Disposed restore'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(BackupPage)).l10n;
    final action = find.text(s.restoreBackup);
    await _reveal(tester, BackupPage, action);
    await tester.tap(action);
    await tester.pump();
    expect(find.text(s.backupChecking), findsOneWidget);
    expect(library.done.isCompleted, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(library.done.isCompleted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a failed checked upload requires a fresh pick and approval on retry',
    (tester) async {
      final library = ReviewLibrary(issue: RestoreIssue.storage);
      var changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: BackupPage(library: library, onChanged: () => changes++),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BackupPage)).l10n;
      final action = find.text(s.restoreBackup);
      await _reveal(tester, BackupPage, action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.restore));
      await tester.pumpAndSettle();
      expect(find.text(s.backupRestoreStorage), findsOneWidget);
      expect(find.text(s.backupRestoreFailed), findsNothing);
      expect(find.text(s.backupRestoredSuccessfully), findsNothing);
      expect(library.picks, 1);
      expect(library.writes, 0);
      expect(changes, 0);

      library.issue = null;
      await tester.tap(find.text(s.retry));
      await tester.pumpAndSettle();
      expect(library.picks, 2);
      expect(find.text(s.backupPreview), findsOneWidget);
      expect(library.writes, 0);
      expect(changes, 0);
      await tester.tap(find.text(s.restore));
      await tester.pumpAndSettle();
      expect(find.text(s.backupRestoreStorage), findsNothing);
      expect(library.writes, 1);
      expect(changes, 1);
    },
  );

  testWidgets(
    'manual restore distinguishes a schedule error from a bad backup',
    (tester) async {
      final library = ReviewLibrary(
        issue: const BackupScheduleUnconfirmed('private'),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: BackupPage(
            library: library,
            onChanged: () => fail('No restore'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BackupPage)).l10n;
      final action = find.text(s.restoreBackup);
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restaurar'));
      await tester.pumpAndSettle();
      expect(library.writes, 0);
      expect(find.text(s.cloudScheduleError), findsOneWidget);
      expect(find.text(s.backupRestoreFailed), findsNothing);
      expect(find.textContaining('private'), findsNothing);
      expect(library.picks, 1);
      await tester.tap(find.text(s.retry));
      await tester.pumpAndSettle();
      expect(library.picks, 2);
      expect(find.text(s.backupPreview), findsOneWidget);
      expect(find.text(s.restore), findsOneWidget);
      expect(library.writes, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(library.writes, 0);
    },
  );

  testWidgets('a stale preview in Spanish prompts review without success', (
    tester,
  ) async {
    final library = ReviewLibrary(issue: RestoreIssue.stale);
    var changes = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: BackupPage(library: library, onChanged: () => changes++),
      ),
    );
    await tester.pumpAndSettle();
    final action = find.text('Restaurar copia de seguridad');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restaurar'));
    await tester.pumpAndSettle();
    expect(library.writes, 0);
    expect(changes, 0);
    expect(
      find.text(
        'La copia de seguridad o la biblioteca ha cambiado. Vuelve a revisar la copia antes de restaurarla.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('RestoreIssue'), findsNothing);
    expect(find.text('Copia de seguridad restaurada con éxito'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Spanish quote-only restore fits at 320 px and confirms success',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = ReviewLibrary(
        plan: const (
          added: 0,
          duplicates: 0,
          unavailable: 0,
          quotes: 1,
          reviews: 0,
          translations: 0,
          warnings: [],
        ),
      );
      var changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: BackupPage(library: library, onChanged: () => changes++),
        ),
      );
      await tester.pumpAndSettle();
      final review = find.text('Restaurar copia de seguridad');
      await _reveal(tester, BackupPage, review);
      await tester.tap(review);
      await tester.pumpAndSettle();
      expect(find.text('Revisar copia de seguridad'), findsOneWidget);
      expect(find.text('1 cita guardada'), findsOneWidget);
      expect(find.textContaining('0 libros'), findsNothing);
      expect(find.textContaining('0 reseñas'), findsNothing);
      expect(find.textContaining('0 traducciones'), findsNothing);
      expect(library.writes, 0);
      await tester.tap(find.text('Restaurar'));
      await tester.pumpAndSettle();
      expect(library.writes, 1);
      expect(changes, 1);
      expect(
        find.text('Copia de seguridad restaurada con éxito'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Drive preview uses localized counts and cancellation in RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    final decision = showBackupPreview(
      tester.element(find.byType(Scaffold)),
      ReviewLibrary().plan,
      fromDrive: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('۱۲ نقل‌قول ذخیره‌شده'), findsOneWidget);
    expect(find.text('۱ نقد محلی'), findsOneWidget);
    expect(find.text('۲ ترجمهٔ ذخیره‌شده'), findsOneWidget);
    await _reveal(
      tester,
      AlertDialog,
      find.textContaining('۲ قانون دسته‌بندی'),
    );
    await _reveal(
      tester,
      AlertDialog,
      find.text('هدف‌های فعلی مطالعه حفظ می‌شوند.'),
    );
    expect(find.textContaining('Existing'), findsNothing);
    final dialog = tester.element(find.byType(AlertDialog));
    expect(Directionality.of(dialog), TextDirection.rtl);
    await tester.tap(find.text(dialog.l10n.cancel));
    await tester.pumpAndSettle();
    expect(await decision, isFalse);
  });

  testWidgets(
    'preview missing chapters and require confirmation before applying a backup',
    (tester) async {
      final library = ReviewLibrary();
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ReaderNavigation),
          matching: find.byIcon(ReaderTab.more.icon),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> review() async {
        expect(find.byType(MorePage), findsOneWidget);
        final backup = find.text('Backup and restore');
        await _reveal(tester, MorePage, backup);
        await tester.tap(backup);
        await tester.pumpAndSettle();
        final restore = find.text('Restore Backup');
        await _reveal(tester, BackupPage, restore);
        await tester.tap(restore);
        await tester.pumpAndSettle();
        expect(find.text('3 chapters have no offline text.'), findsOneWidget);
        expect(find.text('12 saved quotes'), findsOneWidget);
        expect(find.text('1 local review'), findsOneWidget);
        expect(find.text('2 saved translations'), findsOneWidget);
        await _reveal(
          tester,
          AlertDialog,
          find.textContaining('2 category rules'),
        );
        await _reveal(
          tester,
          AlertDialog,
          find.text('Your current reading goals will be kept.'),
        );
        expect(library.writes, 0);
      }

      final receipt = find.text('Books restored: 2. Duplicates skipped: 1.');
      await review();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(library.writes, 0);
      expect(receipt, findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await review();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(library.writes, 1);
      expect(receipt, findsOneWidget);
      expect(tester.getSemantics(receipt), isSemantics(isLiveRegion: true));
      expect(find.text('3 chapters have no offline text.'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final more = find.byType(MorePage);
      expect(more, findsOneWidget);
      final settings = find.descendant(
        of: more,
        matching: find.byIcon(Icons.settings_outlined),
      );
      await tester.scrollUntilVisible(
        settings,
        -200,
        scrollable: find.descendant(
          of: more,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(settings.hitTestable());
      await tester.pumpAndSettle();
      expect(receipt, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets(
    'Import from other apps exposes IReader and LNReader backup actions in RTL and narrow width',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = ReviewLibrary();
      var changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          home: BackupPage(library: library, onChanged: () => changes++),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BackupPage)).l10n;
      expect(
        Directionality.of(tester.element(find.byType(BackupPage))),
        TextDirection.rtl,
      );

      final ireaderTile = find.text(s.backupImportIReader);
      await _reveal(tester, BackupPage, ireaderTile);
      await tester.tap(ireaderTile);
      await tester.pumpAndSettle();
      expect(find.text(s.backupPreview), findsOneWidget);
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(library.picks, 1);
      expect(library.writes, 0);

      final lnReaderTile = find.text(s.backupImportLnReader);
      await _reveal(tester, BackupPage, lnReaderTile);
      await tester.tap(lnReaderTile);
      await tester.pumpAndSettle();
      expect(find.text(s.backupPreview), findsOneWidget);
      await tester.tap(find.text(s.restore));
      await tester.pumpAndSettle();
      expect(library.picks, 2);
      expect(library.writes, 1);
      expect(changes, 1);

      final lnReaderChip = find.text(s.backupLnReader);
      await _reveal(tester, BackupPage, lnReaderChip);
      expect(tester.takeException(), isNull);
    },
  );
}
