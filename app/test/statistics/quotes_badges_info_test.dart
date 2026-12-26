import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart' show ReadingScope;
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';
import 'package:nextreader/features/statistics/presentation/quotes_page.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'statistics_fixture.dart';

class _InterruptedQuotes extends Fake implements QuoteRepository {
  int loads = 0;
  bool unavailable = true;
  bool failCount = false;

  @override
  Future<List<SavedQuote>> load({String? query}) async {
    loads++;
    if (unavailable) throw StateError('Storage unavailable');
    return const [];
  }

  @override
  Future<int> count() async {
    if (failCount) throw StateError('count unavailable');
    return 2;
  }
}

class _RecordingQuotes extends MemoryQuoteStore {
  _RecordingQuotes()
    : super(
        exportFixture: const (
          plain: 'Engine-rendered text',
          markdown: '> Engine-rendered text',
          svg: '<svg></svg>',
        ),
      );

  SavedQuote? submitted;
  bool failSave = false;
  bool failDelete = false;
  bool failExport = false;
  int prepared = 0;
  String? query;
  (int, int, int)? palette;

  @override
  Future<List<SavedQuote>> load({String? query}) {
    this.query = query;
    return super.load(query: query);
  }

  @override
  Future<SavedQuote> save(SavedQuote quote) async {
    submitted = quote;
    if (failSave) throw const FormatException('private engine detail');
    return super.save(quote);
  }

  @override
  Future<void> delete(SavedQuote quote) async {
    if (failDelete) throw StateError('another edit');
    return super.delete(quote);
  }

  @override
  Future<QuoteExports> exports(
    SavedQuote quote, {
    required int background,
    required int foreground,
    required int accent,
  }) async {
    prepared++;
    if (failExport) throw StateError('stale revision');
    palette = (background, foreground, accent);
    return super.exports(
      quote,
      background: background,
      foreground: foreground,
      accent: accent,
    );
  }
}

Future<void> _tapQuote(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _quoteAction(WidgetTester tester, String action) async {
  await _tapQuote(
    tester,
    find.descendant(
      of: find.byType(QuoteCard).first,
      matching: find.byType(PopupMenuButton<VoidCallback>),
    ),
  );
  await _tapQuote(
    tester,
    find.widgetWithText(PopupMenuItem<VoidCallback>, action),
  );
}

Future<void> _enterQuoteField(
  WidgetTester tester,
  String key,
  String value,
) async {
  await _tapQuote(tester, find.byKey(ValueKey('edit-quote-$key')));
  await tester.enterText(find.byKey(ValueKey('quote-$key')), value);
  await _tapQuote(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('compact phones use staggered cards without preparing exports', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(340, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final quotes = _RecordingQuotes();
    await quotes.save(const SavedQuote(text: 'Last', bookTitle: 'Third'));
    await quotes.save(
      SavedQuote(text: 'Clouds over the harbor. ' * 30, bookTitle: 'Second'),
    );
    await quotes.save(const SavedQuote(text: 'First', bookTitle: 'First'));
    await tester.pumpWidget(MaterialApp(home: QuotesPage(repository: quotes)));
    await tester.pumpAndSettle();
    Rect card(String book) => tester.getRect(
      find.byWidgetPredicate((w) => w is QuoteCard && w.bookTitle == book),
    );
    final first = card('First');
    final second = card('Second');
    final third = card('Third');
    expect(first.top, second.top);
    expect(second.left - first.right, closeTo(12, .5));
    expect(third.left, first.left);
    expect(third.top, lessThan(second.bottom));
    expect(quotes.prepared, 0);
  });

  testWidgets(
    'swiping remembers a style without saving the draft or preparing an export',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = await SharedPreferences.getInstance();
      final preferences = ReadingPreferences(store);
      addTearDown(preferences.dispose);
      await preferences.savePreferredQuoteStyle(QuoteStyle.cyberpunk.name);
      final quotes = _RecordingQuotes();
      await tester.pumpWidget(
        ReadingScope(
          preferences: preferences,
          child: MaterialApp(home: QuotesPage(repository: quotes)),
        ),
      );
      await tester.pumpAndSettle();
      await _tapQuote(tester, find.byTooltip('New quote'));
      final s = tester.element(find.byType(QuoteEditorSheet)).l10n;
      expect(find.text(s.quoteCyberpunk), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('quote-styles')),
        const Offset(-320, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text(s.quoteRoseGold), findsOneWidget);
      expect(
        store.getString('preferredQuoteStyle.v1'),
        QuoteStyle.roseGold.name,
      );
      await _tapQuote(tester, find.byTooltip(s.close));
      expect(await quotes.count(), 0);
      await _tapQuote(tester, find.byTooltip(s.quoteNew));
      expect(find.text(s.quoteRoseGold), findsOneWidget);
      await _enterQuoteField(tester, 'text', '  A standalone line  ');
      await _tapQuote(tester, find.byKey(const Key('quote-save')));
      expect(quotes.submitted!.text, 'A standalone line');
      expect(quotes.submitted!.bookTitle, s.general);
      expect(quotes.submitted!.style, QuoteStyle.roseGold);
      expect(quotes.prepared, 0);
    },
  );

  testWidgets('a failed quote count does not hide reading statistics', (
    tester,
  ) async {
    final quotes = _InterruptedQuotes()..failCount = true;
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: StatisticsFixture(snapshot: earnedProfile),
          quotes: quotes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await revealHub(tester, find.text('Reading badges'));
    expect(find.text('Reading badges'), findsOneWidget);
    await revealHub(tester, find.text('Could not load the quote count.'));
    expect(find.text('Could not load the quote count.'), findsOneWidget);
    await tester.ensureVisible(find.text('Retry'));
    await tester.pumpAndSettle();
    quotes.failCount = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('2 saved quote cards'), findsOneWidget);
    expect(quotes.loads, 0);
  });

  for (final lang in ['ar', 'fa']) {
    testWidgets(
      'narrow RTL gallery builds visible cards and exports only on demand in $lang',
      (tester) async {
        final quotes = _RecordingQuotes();
        for (var i = 0; i < 500; i++) {
          await quotes.save(SavedQuote(text: '🌊 $i', bookTitle: 'الكتاب'));
        }
        await tester.binding.setSurfaceSize(const Size(320, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            locale: Locale(lang),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.4)),
              child: child!,
            ),
            home: QuotesPage(repository: quotes),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(QuotesPage));
        final strings = context.l10n;
        expect(Directionality.of(context), TextDirection.rtl);
        expect(
          find.text(lang == 'ar' ? 'اقتباساتي' : 'نقل‌قول‌های من'),
          findsOneWidget,
        );
        expect(
          find.byType(QuoteCard).evaluate().length,
          inInclusiveRange(1, 20),
        );
        expect(quotes.prepared, 0);
        await _quoteAction(tester, strings.quoteExport);
        expect(quotes.prepared, 1);
        expect(find.text(strings.quoteCopyPlain), findsOneWidget);
        expect(find.text(strings.quoteCopyMarkdown), findsOneWidget);
        expect(find.text(strings.quoteCopySvg), findsOneWidget);
        expect(find.text('Copy Markdown blockquote'), findsNothing);
      },
    );
  }

  testWidgets(
    'gallery reports load failure and retries in the selected language',
    (tester) async {
      final quotes = _InterruptedQuotes();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: QuotesPage(repository: quotes),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Reintentar'), findsOneWidget);
      expect(find.textContaining('Storage unavailable'), findsNothing);
      quotes.unavailable = false;
      await tester.tap(find.text('Reintentar'));
      await tester.pumpAndSettle();
      expect(find.text('Aún no hay citas guardadas'), findsOneWidget);
    },
  );

  testWidgets('hub reads a count without loading the quote gallery', (
    tester,
  ) async {
    final quotes = _InterruptedQuotes();
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: StatisticsFixture(snapshot: earnedProfile),
          quotes: quotes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(quotes.loads, 0);
    await revealHub(tester, find.text('My Quotes'));
    expect(find.text('2 saved quote cards'), findsOneWidget);
    expect(quotes.loads, 0);
  });

  testWidgets('earned and locked badges show the supplied progress and units', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: StatisticsFixture(snapshot: earnedProfile),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(ReadingHub)).l10n;
    await revealHub(tester, find.text(strings.insightBadges));
    expect(find.text(strings.insightBadgeCount(2, 4)), findsOneWidget);
    await _tapQuote(tester, find.text('First Chapter'));
    expect(find.text('1/1 ch'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    for (final (amount, units) in const [
      ('28 / 100', '28/100 ch'),
      ('4 / 7', '4/7 d'),
    ]) {
      final compact = find.text(amount);
      expect(tester.widget<Text>(compact).semanticsLabel, units);
      await _tapQuote(tester, compact);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(units),
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    expect(find.text(strings.insightBadgeCount(4, 5)), findsOneWidget);
    expect(find.text('25/25 ch'), findsNothing);
    await _tapQuote(tester, find.text(strings.statsExtra));
    expect(find.text('25/25 ch'), findsOneWidget);
    expect(find.text('70/600 m'), findsOneWidget);
    expect(find.text('50,000/50,000 w'), findsOneWidget);
    Finder badges(String status) => find.byWidgetPredicate(
      (widget) => widget is Icon && widget.semanticLabel == status,
    );
    expect(badges(strings.insightLocked), findsNWidgets(3));
    expect(badges(strings.insightUnlocked), findsNWidgets(6));
  });

  testWidgets(
    'gallery searches through the engine, copies its output and recovers from failures',
    (tester) async {
      final quotes = _RecordingQuotes();
      await quotes.save(
        const SavedQuote(
          text: 'Harbor',
          bookTitle: 'Lights',
          style: QuoteStyle.ocean,
        ),
      );
      quotes.failExport = true;
      await tester.pumpWidget(
        MaterialApp(home: QuotesPage(repository: quotes)),
      );
      await tester.pumpAndSettle();
      expect(quotes.prepared, 0);
      await _quoteAction(tester, 'Export quote card');
      expect(
        find.text('Could not prepare this quote for export.'),
        findsOneWidget,
      );
      expect(quotes.prepared, 1);
      quotes.failExport = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _quoteAction(tester, 'Copy quote');
      expect(quotes.palette, (0xFF0D2538, 0xFFE6F4FA, 0xFF64B5F6));
      expect(copied, 'Engine-rendered text');
      await _quoteAction(tester, 'Export quote card');
      expect(quotes.prepared, 3);
      await _tapQuote(tester, find.text('Copy Markdown blockquote'));
      expect(copied, '> Engine-rendered text');
      expect(find.text('Copy Markdown blockquote'), findsNothing);
      expect(find.text('Markdown quote copied.'), findsOneWidget);
      await _tapQuote(tester, find.byTooltip('Search quotes'));
      await tester.enterText(find.byType(TextField), '  LIGHTS  ');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(quotes.query, '  LIGHTS  ');
      quotes.failDelete = true;
      await _quoteAction(tester, 'Delete quote');
      expect(await quotes.count(), 1);
      await _tapQuote(
        tester,
        find.widgetWithText(FilledButton, 'Delete quote'),
      );
      expect(
        find.text('Could not delete this quote. Refresh and try again.'),
        findsOneWidget,
      );
      expect(await quotes.count(), 1);
      quotes.failDelete = false;
      await _quoteAction(tester, 'Delete quote');
      expect(await quotes.count(), 1);
      await _tapQuote(
        tester,
        find.widgetWithText(FilledButton, 'Delete quote'),
      );
      expect(await quotes.count(), 0);
    },
  );

  testWidgets(
    'editing preserves the displayed revision and keeps failed drafts',
    (tester) async {
      final quotes = _RecordingQuotes();
      final saved = await quotes.save(
        const SavedQuote(text: 'Moon', bookTitle: 'Sky'),
      );
      await tester.pumpWidget(
        MaterialApp(home: QuotesPage(repository: quotes)),
      );
      await tester.pumpAndSettle();
      await _quoteAction(tester, 'Edit quote');
      await _enterQuoteField(tester, 'text', 'Edited moon');
      quotes.failSave = true;
      await _tapQuote(tester, find.byKey(const Key('quote-save')));
      expect(quotes.submitted!.id, saved.id);
      expect(quotes.submitted!.updatedAtMs, saved.updatedAtMs);
      expect(quotes.submitted!.createdAtMs, saved.createdAtMs);
      expect(find.textContaining('private engine detail'), findsNothing);
      expect(find.textContaining('Could not save this quote.'), findsOneWidget);
      expect(find.text('“Edited moon”'), findsOneWidget);
      quotes.failSave = false;
      await _tapQuote(tester, find.byKey(const Key('quote-save')));
      expect((await quotes.load()).single.text, 'Edited moon');
    },
  );

  testWidgets('ReadingHub renders badges and QuoteEditorSheet saves a quote', (
    tester,
  ) async {
    final quotes = _RecordingQuotes();
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: StatisticsFixture(snapshot: earnedProfile),
          quotes: quotes,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await revealHub(tester, find.text('Reading badges'));
    expect(find.text('Reading badges'), findsOneWidget);
    expect(find.text('First Chapter'), findsOneWidget);
    await revealHub(tester, find.text('My Quotes'));
    expect(find.text('My Quotes'), findsOneWidget);

    await _tapQuote(tester, find.text('New quote'));

    await _enterQuoteField(
      tester,
      'text',
      'A pale green flare rose into the fog.',
    );
    await _enterQuoteField(tester, 'book', 'Harbor Signals');
    await _tapQuote(tester, find.byKey(const Key('quote-style')));
    await _tapQuote(tester, find.widgetWithText(PopupMenuItem<int>, 'Forest'));
    await _tapQuote(tester, find.byKey(const Key('quote-save')));

    expect(quotes.submitted!.style, QuoteStyle.gradientForest);
    expect(quotes.submitted!.id, isEmpty);
    expect(quotes.submitted!.createdAtMs, 0);
    expect(quotes.submitted!.updatedAtMs, 0);
    expect(find.text('1 saved quote card'), findsOneWidget);

    await _tapQuote(tester, find.text('Open'));
    expect(find.byType(QuoteCard), findsOneWidget);
    expect(
      find.text('“A pale green flare rose into the fog.”'),
      findsOneWidget,
    );
  });

  testWidgets('AboutPage navigates to Changelog and Help & FAQ', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.pumpAndSettle();

    expect(find.text('About Omnira'), findsOneWidget);
    expect(find.text('Changelog'), findsOneWidget);
    expect(find.text('Help & FAQ'), findsOneWidget);
    expect(find.text('Open-source licenses'), findsOneWidget);

    await _tapQuote(tester, find.text('Changelog'));
    expect(find.text('IReader Migration Preview'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await _tapQuote(tester, find.text('Help & FAQ'));
    expect(find.text('How do I add novel sources?'), findsOneWidget);
  });
}
