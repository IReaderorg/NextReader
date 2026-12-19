import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/backup_page.dart';
import 'package:nextreader/features/library/presentation/backup_preview.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

class ReviewLibrary extends PreviewLibrary {
  ReviewLibrary({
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

  final BackupReport plan;
  int writes = 0;
  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    if (!await approve(plan)) return null;
    writes++;
    return plan;
  }
}

void main() {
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
      await tester.ensureVisible(review);
      await tester.pumpAndSettle();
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
    expect(find.textContaining('۲ قانون دسته‌بندی'), findsOneWidget);
    expect(find.text('هدف‌های فعلی مطالعه حفظ می‌شوند.'), findsOneWidget);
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
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More').last);
      await tester.pumpAndSettle();
      Future<void> review() async {
        await tester.tap(find.text('Backup and restore'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Restore Backup'));
        await tester.pumpAndSettle();
        expect(find.textContaining('2 category rules'), findsOneWidget);
        expect(
          find.text('Your current reading goals will be kept.'),
          findsOneWidget,
        );
        expect(find.textContaining('3 chapters'), findsWidgets);
        expect(find.text('12 saved quotes'), findsOneWidget);
        expect(find.text('1 local review'), findsOneWidget);
        expect(find.text('2 saved translations'), findsOneWidget);
      }

      await review();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(library.writes, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await review();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(library.writes, 1);
    },
  );
}
