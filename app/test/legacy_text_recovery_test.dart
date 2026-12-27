import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/backup_page.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:nextreader/l10n/app_strings.dart';

class _Manual implements BackupRepository {
  int restores = 0;
  int changes = 0;

  @override
  Future<bool> backup({bool Function()? stillApproved}) async => false;

  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    restores++;
    return null;
  }
}

class _Recovery extends _Manual implements LegacyTextRecovery {
  int picks = 0;
  int writes = 0;
  final decisions = <bool>[];
  LegacyRecovery? plan = (books: 2, chapters: 12);
  Object? readError;
  Exception? writeError;

  @override
  Future<LegacyRecovery?> recoverLegacyText(
    Future<bool> Function(LegacyRecovery) approve,
  ) async {
    picks++;
    if (readError case final error?) throw error;
    final preview = plan;
    if (preview == null) return null;
    final approved = await approve(preview);
    decisions.add(approved);
    if (!approved) return null;
    if (writeError case final issue?) throw issue;
    writes++;
    return preview;
  }
}

Future<AppStrings> _mount(
  WidgetTester tester,
  _Manual library, {
  String language = 'es',
  bool narrow = false,
}) async {
  if (narrow) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: const Scaffold(),
    ),
  );
  await tester.pumpAndSettle();
  final navigator = Navigator.of(tester.element(find.byType(Scaffold)));
  unawaited(
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) =>
            BackupPage(library: library, onChanged: () => library.changes++),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(BackupPage)).l10n;
}

Future<double> _reveal(
  WidgetTester tester,
  String label, {
  double delta = 200,
}) async {
  final target = find.text(label);
  final scrollable = find.descendant(
    of: find.byType(BackupPage),
    matching: find.byType(Scrollable),
  );
  await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
  await tester.pumpAndSettle();
  expect(target, findsOneWidget);
  return tester.getTopLeft(target).dy +
      tester.state<ScrollableState>(scrollable).position.pixels;
}

Future<void> _tap(
  WidgetTester tester,
  String label, {
  double delta = 200,
}) async {
  await _reveal(tester, label, delta: delta);
  await tester.tap(find.text(label));
  await tester.pump();
}

Finder _approvalDetail(AppStrings s, int chapters, int books) => find.text(
  [
    s.libraryCareArchiveAll,
    s.backupRecoverDetail(chapters, books),
  ].join('\n\n'),
);

void main() {
  testWidgets('manual restore stays separate when recovery is unavailable', (
    tester,
  ) async {
    final library = _Manual();
    final s = await _mount(tester, library);
    expect(find.text(s.backupRecoverText), findsNothing);
    await _tap(tester, s.restoreBackup);
    await tester.pumpAndSettle();
    expect(library.restores, 1);
    expect(library.changes, 0);
  });

  testWidgets(
    'Spanish recovery at 320 px previews counts and requires a separate approval',
    (tester) async {
      final library = _Recovery();
      final s = await _mount(tester, library, narrow: true);
      expect(s.backupRecoverText, 'Recuperar texto faltante');
      // The lazy list can evict the previous tile at double text scale.
      final restoreTop = await _reveal(tester, s.restoreBackup);
      final recoveryTop = await _reveal(tester, s.backupRecoverText);
      expect(find.textContaining('IReader (ZIP o Protobuf)'), findsOneWidget);
      expect(recoveryTop, greaterThan(restoreTop));
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      expect(library.restores, 0);
      expect(library.writes, 0);
      expect(find.text('¿Recuperar el texto?'), findsOneWidget);
      expect(
        find.byType(LinearProgressIndicator, skipOffstage: false),
        findsNothing,
      );
      final detail = _approvalDetail(s, 12, 2);
      expect(detail, findsOneWidget);
      expect(find.textContaining('Capítulos vacíos · 12'), findsOneWidget);
      expect(find.textContaining('Libros · 2'), findsOneWidget);
      expect(
        find.textContaining('En Android, confirmar detiene'),
        findsOneWidget,
      );
      await Scrollable.ensureVisible(tester.element(detail), alignment: 1);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(detail).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text(s.cancel)).dy),
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      for (final label in [s.cancel, s.backupRecoverConfirm]) {
        final action = find.text(label);
        expect(action.hitTestable(), findsOneWidget);
        expect(
          tester.getSemantics(action),
          isSemantics(isButton: true, hasTapAction: true),
        );
      }
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(library.decisions, [false]);
      expect(library.changes, 0);
      expect(find.byType(SnackBar), findsNothing);
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recuperar'));
      await tester.pumpAndSettle();
      expect(library.decisions, [false, true]);
      expect(library.writes, 1);
      expect(library.changes, 1);
      expect(
        find.text('Texto recuperado\nCapítulos · 12\nLibros · 2'),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BackupPage), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Escape declines an Arabic preview and keyboard retry accepts it',
    (tester) async {
      final library = _Recovery()..plan = (books: 1, chapters: 3);
      final s = await _mount(tester, library, language: 'ar');
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(AlertDialog))),
        TextDirection.rtl,
      );
      expect(
        find.textContaining(
          'الفصول الفارغة التي ستُملأ · ${s.formatNumber(3)}',
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(library.decisions, [false]);
      expect(library.changes, 0);
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text(s.backupRecoverConfirm)),
        isSemantics(isFocused: true),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(library.decisions, [false, true]);
      expect(library.changes, 1);
      expect(find.text(s.backupRecoverDone(3, 1)), findsOneWidget);
    },
  );

  testWidgets(
    'picker cancellation is silent and zero matches cannot be approved',
    (tester) async {
      final library = _Recovery()..plan = null;
      final s = await _mount(tester, library);
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(library.decisions, isEmpty);
      await _tap(tester, s.restoreBackup, delta: -200);
      await tester.pumpAndSettle();
      expect(library.restores, 1);
      expect(library.picks, 1);
      library.plan = (books: 0, chapters: 0);
      await _tap(tester, s.backupRecoverText);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.backupRecoverEmpty), findsOneWidget);
      expect(library.decisions, [false]);
      expect(library.changes, 0);
      expect(library.writes, 0);
    },
  );

  testWidgets('a stale review requires a new pick and explicit approval', (
    tester,
  ) async {
    final library = _Recovery()..writeError = RestoreIssue.stale;
    final s = await _mount(tester, library);
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.backupRecoverConfirm));
    await tester.pumpAndSettle();
    expect(find.text(s.backupRecoverChanged), findsOneWidget);
    expect(library.writes, 0);
    expect(library.changes, 0);
    library.writeError = null;
    library.plan = (books: 1, chapters: 2);
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    expect(_approvalDetail(s, 2, 1), findsOneWidget);
    expect(library.picks, 2);
    expect(library.changes, 0);
    await tester.tap(find.text(s.backupRecoverConfirm));
    await tester.pumpAndSettle();
    expect(library.writes, 1);
    expect(library.changes, 1);
    expect(find.text(s.backupRecoverDone(2, 1)), findsOneWidget);
  });

  testWidgets('an unconfirmed schedule stop requires a new approval', (
    tester,
  ) async {
    final library = _Recovery()
      ..writeError = const BackupScheduleUnconfirmed('private');
    final s = await _mount(tester, library);
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.backupRecoverConfirm));
    await tester.pumpAndSettle();
    expect(find.text(s.cloudScheduleError), findsOneWidget);
    expect(find.text(s.backupRecoverFailed), findsNothing);
    expect(find.textContaining('private'), findsNothing);
    expect(library.changes, 0);
    expect(library.writes, 0);
    library.writeError = null;
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    expect(find.text(s.backupRecoverTitle), findsOneWidget);
    expect(library.writes, 0);
    await tester.tap(find.text(s.backupRecoverConfirm));
    await tester.pumpAndSettle();
    expect(library.writes, 1);
    expect(library.changes, 1);
  });

  testWidgets('unreadable and oversized files show safe localized reasons', (
    tester,
  ) async {
    final library = _Recovery()
      ..readError = StateError('private-file-and-content');
    final s = await _mount(tester, library);
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    expect(find.text(s.backupRecoverFailed), findsOneWidget);
    expect(find.textContaining('private-file'), findsNothing);
    library.readError = RestoreIssue.limit;
    await _tap(tester, s.backupRecoverText);
    await tester.pumpAndSettle();
    expect(find.text(s.backupRecoverLimit), findsOneWidget);
    expect(library.decisions, isEmpty);
    expect(library.changes, 0);
    expect(library.writes, 0);
  });
}
