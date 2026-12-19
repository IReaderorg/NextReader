import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/generated/data/kv.dart' show KvEntry;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library.dart'
    show RestoreIssue;
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';

const _draft = SavedQuote(
  text: 'Light <falls> & lingers.',
  bookTitle: 'Lanterns',
  author: 'M. Vale',
  chapterTitle: 'The harbor 🌊',
  style: QuoteStyle.ocean,
);

SavedQuote _edited(SavedQuote quote) => SavedQuote(
  id: quote.id,
  text: 'The harbor mist lifted slowly.',
  bookTitle: quote.bookTitle,
  author: quote.author,
  chapterTitle: quote.chapterTitle,
  style: QuoteStyle.forest,
  createdAtMs: quote.createdAtMs,
  updatedAtMs: quote.updatedAtMs,
);

Future<QuoteExports> _exports(QuoteRepository store, SavedQuote quote) =>
    store.exports(
      quote,
      background: 0xFF0D2538,
      foreground: 0xFFE6F4FA,
      accent: 0xFF64B5F6,
    );

void quoteTests() {
  group('Saved quotes', () {
    late Directory dir;
    late String db;
    late NativeLibrary library;
    late EngineQuoteStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nextreader-quotes-');
      addTearDown(() => dir.delete(recursive: true));
      db = '${dir.path}/library.sqlite3';
      library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      store = EngineQuoteStore(database: db);
    });

    testWidgets(
      'creates, searches and protects edited cards from stale writes',
      (tester) async {
        expect(await store.count(), 0);
        final first = await store.save(
          const SavedQuote(
            text: '  Light <falls> & lingers.\n',
            bookTitle: ' Lanterns ',
            author: ' M. Vale ',
            chapterTitle: ' The harbor 🌊 ',
            style: QuoteStyle.ocean,
          ),
        );
        expect(first.text, _draft.text);
        expect(first.bookTitle, _draft.bookTitle);
        expect(first.author, _draft.author);
        expect(first.chapterTitle, _draft.chapterTitle);
        expect(first.id, isNotEmpty);
        expect(first.createdAtMs, greaterThan(0));
        expect(first.updatedAtMs, first.createdAtMs);
        expect(first.style, QuoteStyle.ocean);
        await library.releaseIdleConnections();
        final reopened = EngineQuoteStore(database: db);
        expect((await reopened.load(query: '  LIGHT  ')).single.id, first.id);
        expect((await reopened.load(query: 'lanterns')).single.id, first.id);
        expect(
          (await reopened.load(query: 'Vale')).single.chapterTitle,
          'The harbor 🌊',
        );
        expect(await reopened.load(query: 'missing'), isEmpty);
        final changed = await reopened.save(_edited(first));
        expect(changed.id, first.id);
        expect(changed.createdAtMs, first.createdAtMs);
        expect(changed.updatedAtMs, greaterThan(first.updatedAtMs));
        expect(changed.style, QuoteStyle.forest);
        await expectLater(store.save(_edited(first)), throwsA(anything));
        await expectLater(store.delete(first), throwsA(anything));
        await expectLater(_exports(store, first), throwsA(anything));
        expect((await store.load()).single.text, _edited(first).text);
        await store.delete(changed);
        expect(await store.count(), 0);
        await expectLater(store.save(_edited(changed)), throwsA(anything));
        expect(await store.load(), isEmpty);
      },
    );

    testWidgets('renders plain, Markdown and SVG from one persisted revision', (
      tester,
    ) async {
      final quote = await store.save(_draft);
      final output = await _exports(store, quote);
      expect(output.plain, contains('“Light <falls> & lingers.”'));
      expect(output.plain, contains('Lanterns · M. Vale · The harbor 🌊'));
      expect(output.markdown, contains('> Light &lt;falls&gt; &amp; lingers.'));
      expect(output.markdown, isNot(contains('<falls>')));
      expect(output.svg, contains('<svg '));
      expect(output.svg, contains('#0D2538'));
      expect(output.svg, contains('#E6F4FA'));
      expect(output.svg, contains('#64B5F6'));
      expect(output.svg, contains('Light &lt;falls&gt; &amp; lingers.'));
      expect(output.svg, isNot(contains('<falls>')));
    });

    testWidgets(
      'imports the old preferences list once without resurrecting deletes',
      (tester) async {
        const key = 'flutter.reading.quotes.v1';
        const created = 1700000000123;
        final payload = jsonEncode([
          {
            'id': 'q1',
            'text': _draft.text,
            'bookTitle': _draft.bookTitle,
            'author': _draft.author,
            'chapterTitle': _draft.chapterTitle,
            'style': 'ocean',
            'createdAtMs': created,
          },
        ]);
        Future<void> importQuotes() => api.kvImport(
          db: db,
          entries: [
            KvEntry(
              key: key,
              valueType: 'String',
              valueJson: jsonEncode(payload),
            ),
          ],
        );
        await importQuotes();
        final quote = (await store.load()).single;
        expect(quote.id, 'q1');
        expect(quote.createdAtMs, created);
        expect(quote.style, QuoteStyle.ocean);
        expect(quote.chapterTitle, _draft.chapterTitle);
        expect(
          (await api.kvGetAll(db: db)).map((entry) => entry.key),
          isNot(contains(key)),
        );
        await store.delete(quote);
        await library.releaseIdleConnections();
        await importQuotes();
        expect(await store.count(), 0);
      },
    );

    testWidgets('deleting a quote during review prevents stale recreation', (
      tester,
    ) async {
      final quote = await store.save(_draft);
      final archive = await library.backupBytes();
      await expectLater(
        library.restoreBytes('quotes.nrb', archive, (plan) async {
          expect(plan.quotes, 1);
          await store.delete(quote);
          return true;
        }),
        throwsA(RestoreIssue.stale),
      );
      expect(await store.count(), 0);
    });

    testWidgets(
      'restores a quotes-only archive without inventing a library book',
      (tester) async {
        final first = await store.save(_draft);
        final archive = await library.backupBytes();
        final restored = NativeLibrary(
          database: '${dir.path}/restored.sqlite3',
        );
        addTearDown(restored.releaseIdleConnections);
        final destination = EngineQuoteStore(database: restored.database);
        final result = await restored.restoreBytes('quotes.nrb', archive, (
          plan,
        ) async {
          expect(plan.added, 0);
          expect(plan.quotes, 1);
          expect(await destination.count(), 0);
          return true;
        });
        expect(result!.quotes, 1);
        expect(await restored.books(), isEmpty);
        final quote = (await destination.load()).single;
        expect(quote.id, first.id);
        expect(quote.updatedAtMs, first.updatedAtMs);
        expect(quote.text, first.text);
        await destination.save(_edited(quote));
        await restored.restoreBytes('quotes.nrb', archive, (_) async => true);
        expect((await destination.load()).single.text, _edited(quote).text);
      },
    );
  });
}
