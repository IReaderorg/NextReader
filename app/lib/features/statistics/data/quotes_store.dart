import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/quotes.dart';

QuoteRepository createQuoteStore() =>
    useTestStores ? MemoryQuoteStore() : EngineQuoteStore();

final class EngineQuoteStore implements QuoteRepository {
  EngineQuoteStore({String? database}) : _db = EngineDatabase(database);
  final EngineDatabase _db;

  SavedQuote _fromWire(wire.QuoteRecord record) => SavedQuote(
    id: record.id,
    text: record.text,
    bookTitle: record.bookTitle,
    author: record.author,
    chapterTitle: record.chapterTitle,
    style: QuoteStyle.values.byName(record.style.name),
    createdAtMs: record.createdAtMs,
    updatedAtMs: record.updatedAtMs,
  );

  @override
  Future<int> count() async => api.quoteCount(db: await _db.path);

  @override
  Future<List<SavedQuote>> load({String? query}) async {
    final records = await api.quoteList(db: await _db.path, query: query);
    return [for (final record in records) _fromWire(record)];
  }

  @override
  Future<SavedQuote> save(SavedQuote quote) async => _fromWire(
    await api.quoteSave(
      db: await _db.path,
      entry: wire.QuoteRecord(
        id: quote.id,
        text: quote.text,
        bookTitle: quote.bookTitle,
        author: quote.author,
        chapterTitle: quote.chapterTitle,
        style: wire.QuoteStyle.values.byName(quote.style.name),
        createdAtMs: quote.createdAtMs,
        updatedAtMs: quote.updatedAtMs,
      ),
    ),
  );

  @override
  Future<void> delete(SavedQuote quote) async => api.quoteDelete(
    db: await _db.path,
    id: quote.id,
    updatedAtMs: quote.updatedAtMs,
  );

  @override
  Future<QuoteExports> exports(
    SavedQuote quote, {
    required int background,
    required int foreground,
    required int accent,
  }) async {
    final values = await api.quoteExports(
      db: await _db.path,
      id: quote.id,
      updatedAtMs: quote.updatedAtMs,
      background: background,
      foreground: foreground,
      accent: accent,
    );
    return (plain: values.plain, markdown: values.markdown, svg: values.svg);
  }
}

/// Widget tests supply already-rendered exports. Only Rust formats real cards.
class MemoryQuoteStore implements QuoteRepository {
  MemoryQuoteStore({this.exportFixture});

  final QuoteExports? exportFixture;
  final _quotes = <String, SavedQuote>{};
  int _revision = 0;

  @override
  Future<int> count() async => _quotes.length;

  @override
  Future<List<SavedQuote>> load({String? query}) async {
    final filter = query?.trim().toLowerCase() ?? '';
    return [
      for (final quote in _quotes.values.toList().reversed)
        if (filter.isEmpty ||
            [
              quote.text,
              quote.bookTitle,
              quote.author,
              quote.chapterTitle,
            ].any((field) => field.toLowerCase().contains(filter)))
          quote,
    ];
  }

  @override
  Future<SavedQuote> save(SavedQuote quote) async {
    final revision = ++_revision;
    final saved = SavedQuote(
      id: quote.id.isEmpty ? 'fixture-$revision' : quote.id,
      text: quote.text,
      bookTitle: quote.bookTitle,
      author: quote.author,
      chapterTitle: quote.chapterTitle,
      style: quote.style,
      createdAtMs: quote.id.isEmpty ? revision : quote.createdAtMs,
      updatedAtMs: revision,
    );
    _quotes[saved.id] = saved;
    return saved;
  }

  @override
  Future<void> delete(SavedQuote quote) async {
    _quotes.remove(quote.id);
  }

  @override
  Future<QuoteExports> exports(
    SavedQuote quote, {
    required int background,
    required int foreground,
    required int accent,
  }) async => exportFixture ?? (throw StateError('No quote export fixture.'));
}
