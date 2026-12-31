import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/sources/domain/public_book_page.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/book_snapshot_session.dart';
import 'package:omnira/features/sources/presentation/book_web_page.dart';
import 'package:omnira/features/sources/presentation/book_web_view.dart';
import 'package:omnira/features/sources/presentation/web_book_snapshot.dart';
import 'package:omnira/l10n/app_strings.dart';

final _target = (
  bookId: 7,
  revision: 3,
  sourceId: 'sample',
  bookUrl: Uri.parse('https://books.invalid/book'),
);
const _literal = '<a href="https://books.invalid/link">Example & writer</a>';
const _details = BookPageAction.details;
final _denied = throwsA(isA<SourceFailure>());

class _Page implements PublicBookPagePort {
  _Page(this.lines, {this.markup = false});

  final List<String> lines;
  final bool markup;
  final calls = <String>[];

  @override
  Future<PublicBookPage> open(BookPageTarget target) async {
    expect(target, _target);
    calls.add('open');
    return (
      sessionId: 'session',
      pageId: 'page',
      origin: 'https://books.invalid',
      actions: {_details},
      paragraphs: lines,
      display: Uint8List(markup ? 16 : 0),
    );
  }

  @override
  Future<BookPageReview> prepare(
    String sessionId,
    String pageId,
    BookPageAction action,
  ) async {
    calls.add('prepare $sessionId $pageId ${action.name}');
    return (
      receipt: 'review',
      publicationStatus: null,
      title: 'Reviewed',
      author: 'Writer',
      chapterCount: 0,
    );
  }

  @override
  Future<void> apply(
    String sessionId,
    String pageId,
    BookPageAction action,
    String receipt,
  ) async {
    calls.add('apply $sessionId $pageId ${action.name} $receipt');
  }

  @override
  Future<void> discard(String sessionId, String receipt) async =>
      calls.add('discard $sessionId $receipt');

  @override
  Future<void> close(String sessionId) async => calls.add('close $sessionId');
}

Widget _app(Widget body, {bool narrow = false}) => MaterialApp(
  localizationsDelegates: AppStrings.delegates,
  supportedLocales: AppStrings.supportedLocales,
  locale: Locale(narrow ? 'ar' : 'en'),
  theme: ReaderDesign.theme(
    narrow ? Palette.ink : Palette.night,
    Brightness.dark,
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(narrow ? 1.8 : 1)),
    child: child!,
  ),
  home: Scaffold(body: body),
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets(
    'live Fetch reviews the supplied document without opening a second URL',
    (tester) async {
      final port = _Page(['Different response']);
      final view = await fetchedBookPage(port, _target, (
        sessionId: 'one-use',
        pageId: 'approved',
        origin: _target.bookUrl.origin,
        actions: {_details},
        display: Uint8List(0),
        paragraphs: ['Selected book'],
      ));
      await tester.pumpWidget(_app(Builder(builder: view.build)));
      await tester.pumpAndSettle();
      expect(port.calls, isEmpty);
      expect(
        find.textContaining('Selected book', findRichText: true),
        findsOneWidget,
      );
      final review = await view.prepare(_details, 'approved');
      expect(review.receipt, 'review');
      expect(port.calls, ['prepare one-use approved details']);
      view.dispose();
      expect(port.calls.last, 'close one-use');
    },
  );

  testWidgets(
    'a web preview refuses mixed, missing and unbounded projections',
    (tester) async {
      for (final page in [
        _Page([]),
        _Page([], markup: true),
        _Page(['text'], markup: true),
        _Page(['text', '']),
        _Page(List.filled(8193, 'line')),
        _Page(['x' * 4097]),
        _Page(List.filled(257, 'x' * 4096)),
      ]) {
        await expectLater(webBookSnapshot(page)(_target), _denied);
        expect(page.calls, ['open', 'close session']);
      }
    },
  );

  testWidgets(
    'a session cannot be reassigned to another document or accepted while covered',
    (tester) async {
      final page = _Page(['Public book']);
      final web = await webBookSnapshot(page)(_target);
      addTearDown(web.dispose);
      await expectLater((web as BookSnapshotSession).open(_target), _denied);
      expect(page.calls, ['open']);
      await tester.pumpWidget(
        _app(TickerMode(enabled: false, child: Builder(builder: web.build))),
      );
      await tester.pumpAndSettle();
      expect(web.value.actions, isEmpty);
      await expectLater(web.prepare(_details, 'page'), _denied);
      expect(page.calls, ['open', 'close session']);
    },
  );

  testWidgets(
    'the largest allowed list scrolls by keyboard without building every paragraph',
    (tester) async {
      final page = _Page(List.filled(8192, 'x' * 128));
      final web = await webBookSnapshot(page)(_target);
      addTearDown(web.dispose);
      await tester.pumpWidget(_app(Builder(builder: web.build)));
      await tester.pumpAndSettle();
      expect(web.value.actions, {_details});
      expect(find.byType(ChapterBody).evaluate().length, lessThan(8192));
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scroll.position.pixels, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(page.calls, ['open']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'plain pages render literal text lazily, support RTL and never open links',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final page = _Page([
        'عنوان',
        _literal,
        ...List.filled(62, 'فقرة قصيرة'),
        'نهاية',
      ]);
      final web = await webBookSnapshot(page)(_target);
      addTearDown(web.dispose);
      expect(web, isA<BookSnapshotView>());
      expect(web.value.actions, isEmpty);
      await expectLater(web.prepare(_details, 'page'), _denied);
      page.lines[1] = 'Changed after approval';
      await tester.pumpWidget(_app(Builder(builder: web.build), narrow: true));
      await tester.pumpAndSettle();
      expect(web.value.actions, {_details});
      expect(find.byType(AndroidView), findsNothing);
      expect(find.byType(HtmlElementView), findsNothing);
      final visible = tester
          .widgetList<ChapterBody>(find.byType(ChapterBody))
          .map((row) => row.text);
      expect(visible, containsAllInOrder(['عنوان', _literal]));
      expect(visible, isNot(contains('نهاية')));
      final scroll = find.byType(ListView);
      await tester.scrollUntilVisible(
        find.byWidgetPredicate((w) => w is ChapterBody && w.text == 'نهاية'),
        300,
        scrollable: find
            .descendant(of: scroll, matching: find.byType(Scrollable))
            .first,
      );
      expect(tester.takeException(), isNull);
      expect(page.calls, ['open']);
      await web.prepare(_details, 'page');
      await tester.pumpWidget(const SizedBox());
      await expectLater(web.apply(_details, 'page', 'review'), _denied);
      expect(page.calls, [
        'open',
        'prepare session page details',
        'close session',
      ]);
    },
  );

  testWidgets(
    'the linked reader requests the preview, reviews, then applies once',
    (tester) async {
      final page = _Page([_literal, 'Second paragraph']);
      final services = AppServices.create(
        openBookPreview: webBookSnapshot(page),
      );
      addTearDown(services.dispose);
      var changed = 0;
      await tester.pumpWidget(
        AppServicesScope(
          services: services,
          child: _app(
            Builder(
              builder: (context) => IconButton(
                icon: const Icon(Icons.public),
                onPressed: () => showBookWebPage(
                  context,
                  target: _target,
                  title: 'Book',
                  preview: true,
                  onCommitted: () => changed++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(page.calls, isEmpty);
      Future<void> press(Finder control) async {
        await tester.tap(control);
        await tester.pumpAndSettle();
      }

      await press(find.byIcon(Icons.public));
      expect(
        find.text('Saved preview of the public book page'),
        findsOneWidget,
      );
      expect(page.calls, ['open']);
      await press(find.byTooltip('Fetch Actions'));
      expect(find.text('Fetch All Chapters'), findsNothing);
      await press(find.text('Fetch Book Details'));
      expect(find.text('Reviewed'), findsOneWidget);
      expect(page.calls, ['open', 'prepare session page details']);
      await press(find.text('Cancel'));
      await press(find.byTooltip('Fetch Actions'));
      await press(find.text('Fetch Book Details'));
      expect(changed, 0);
      await press(find.text('Apply'));
      expect(changed, 1);
      expect(page.calls, [
        'open',
        'prepare session page details',
        'discard session review',
        'prepare session page details',
        'apply session page details review',
        'close session',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a detached preview cannot revive its approval on resume', (
    tester,
  ) async {
    final page = _Page(['Public book']);
    final web = await webBookSnapshot(page)(_target);
    addTearDown(web.dispose);
    await tester.pumpWidget(_app(Builder(builder: web.build)));
    await tester.pumpAndSettle();
    await web.prepare(_details, 'page');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await expectLater(web.apply(_details, 'page', 'review'), _denied);
    expect(web.value.actions, isEmpty);
    expect(page.calls, [
      'open',
      'prepare session page details',
      'close session',
    ]);
  });
}
