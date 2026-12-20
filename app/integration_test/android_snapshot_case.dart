import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/sources/domain/public_book_page.dart';
import 'package:nextreader/features/sources/presentation/android_book_snapshot.dart';
import 'package:nextreader/features/sources/presentation/book_web_page.dart';
import 'package:nextreader/features/sources/presentation/book_web_view.dart';
import 'package:nextreader/l10n/app_strings.dart';

final _book = (
  bookId: 7,
  revision: 1,
  sourceId: 'fixture',
  bookUrl: Uri.parse('https://books.invalid/example'),
);

// Only the content port is synthetic. The registered Android platform view
// must acknowledge a visible draw and recheck visibility for the review.
class _Page implements PublicBookPagePort {
  final calls = <Object>[];

  @override
  Future<PublicBookPage> open(BookPageTarget target) async {
    calls.add(target);
    return (
      sessionId: 'session',
      pageId: 'page',
      origin: 'https://books.invalid',
      actions: {BookPageAction.details},
      paragraphs: const <String>[],
      display: utf8.encode(
        '<!doctype html><meta charset=utf-8>'
        '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; base-uri \'none\'; form-action \'none\'">'
        '<body><p dir=auto>Example &amp; Writer</p><p dir=auto>مثال</p>',
      ),
    );
  }

  @override
  Future<BookPageReview> prepare(
    String sessionId,
    String pageId,
    BookPageAction action,
  ) async {
    calls.add((sessionId, pageId, action));
    return (
      receipt: 'review',
      title: 'Example & Writer',
      author: 'Example',
      publicationStatus: null,
      chapterCount: 0,
    );
  }

  @override
  Future<void> discard(String sessionId, String receipt) async =>
      calls.add((sessionId, receipt));

  @override
  Future<void> close(String sessionId) async => calls.add(sessionId);

  @override
  Future<void> apply(
    String sessionId,
    String pageId,
    BookPageAction action,
    String receipt,
  ) async => calls.add('unexpected apply');
}

void androidSnapshotCase() {
  testWidgets(
    'a drawn Android book preview allows an explicit offline review',
    (tester) async {
      Future<void> settle() async {
        await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 3),
        );
      }

      final page = _Page();
      final services = AppServices.create(
        openBookWebView: androidBookSnapshot(page),
      );
      addTearDown(services.dispose);
      await tester.pumpWidget(
        AppServicesScope(
          services: services,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (context) => IconButton(
                    icon: const Icon(Icons.public_rounded),
                    tooltip: context.l10n.bookWebOpen,
                    onPressed: () => showBookWebPage(
                      context,
                      target: _book,
                      title: 'Example',
                      onCommitted: () => page.calls.add('unexpected commit'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle();
      final open = find.byIcon(Icons.public_rounded);
      final labels = tester.element(open).l10n;
      expect(page.calls, isEmpty);
      await tester.tap(open);

      // Platform callbacks can outlive a Flutter frame. Bound both waits and
      // fail immediately when the session closes before the expected control.
      Future<void> visible(Finder finder) async {
        final end = tester.binding.clock.fromNowBy(const Duration(seconds: 16));
        do {
          await tester.pump(const Duration(milliseconds: 100));
        } while (finder.evaluate().isEmpty &&
            page.calls.lastOrNull != 'session' &&
            tester.binding.clock.now().isBefore(end));
        expect(finder, findsOneWidget);
        await settle();
      }

      final actions = find.byTooltip(labels.bookWebActions);
      await visible(actions);
      expect(tester.getSize(find.byType(AndroidView)).isEmpty, isFalse);
      expect(page.calls, [_book]);
      await tester.tap(actions);
      await settle();
      expect(page.calls, [_book]);
      final details = find.text(labels.bookWebDetails);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await visible(find.text('Example & Writer'));
      await tester.tap(find.text(labels.cancel));
      await settle();
      await tester.tap(find.byTooltip(labels.close));
      await settle();
      expect(find.byType(AndroidView), findsNothing);
      expect(page.calls, [
        _book,
        ('session', 'page', BookPageAction.details),
        ('session', 'review'),
        'session',
      ]);
    },
  );
}
