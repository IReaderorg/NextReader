import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/browse_feed.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_catalog.dart';
import 'package:nextreader/features/sources/domain/use_cases.dart';

import 'fixtures.dart';

Source edition() {
  final s = decodeSources(sourceJson).sources.single;
  return Source(
    id: s.id,
    name: s.name,
    base: s.base,
    language: s.language,
    version: s.version,
    browse: s.browse,
    search: s.search,
    summary: s.summary,
    toc: s.toc,
    chapters: s.chapters,
    content: s.content,
    orders: const [SourceOrder.popular, SourceOrder.latest],
  );
}

class OrderedShelf implements OrderedCatalog {
  final calls = <String>[];
  Completer<void>? hold;
  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    calls.add('${order.name} $page');
    if (order == SourceOrder.popular && hold != null) await hold!.future;
    final id = page.clamp(1, 2);
    return [
      (
        title: '${order.name} $id',
        author: 'Water',
        url: source.base.resolve('${order.name}/$id'),
      ),
    ];
  }

  @override
  Future<List<RemoteBook>> browse(Source s, String query, int page) async {
    calls.add('query $query $page');
    return [
      (title: 'Found $query', author: 'Water', url: s.base.resolve('match')),
    ];
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) =>
      throw StateError('Unexpected details');
  @override
  Future<String> read(Source source, RemoteChapter chapter) =>
      throw StateError('Unexpected chapter');
}

void main() {
  test('only verified listings reach the selected adapter, and orders never leak into search', () async {
    final source = edition();
    final html = OrderedShelf();
    final scripts = OrderedShelf();
    final find = FindBooks(SourceCatalog(html: html, scripts: scripts));
    expect(
      (await find(
        [source],
        '',
        2,
        order: SourceOrder.latest,
      )).matches.single.book.title,
      'latest 2',
    );
    expect(
      (await find(
        [source],
        'ocean',
        1,
        order: SourceOrder.latest,
      )).matches.single.book.title,
      'Found ocean',
    );
    expect(
      (await find([source], '', 1, order: SourceOrder.rating)).errors,
      isNotEmpty,
    );
    expect(html.calls, ['latest 2', 'query ocean 1']);
    expect(scripts.calls, isEmpty);
  });
  test(
    'switching order rejects late pages and a repeated last page stops loading',
    () async {
      final source = edition();
      final catalog = OrderedShelf()..hold = Completer<void>();
      final feed = BrowseFeed([source], FindBooks(catalog));
      final old = feed.load();
      await feed.restart(order: SourceOrder.latest);
      catalog.hold!.complete();
      await old;
      expect(feed.matches.single.book.title, 'latest 1');
      expect(feed.more, isTrue);
      await Future.wait([feed.load(), feed.load()]);
      expect(feed.matches.map((m) => m.book.title), ['latest 1', 'latest 2']);
      await feed.load();
      expect(feed.more, isFalse);
      await feed.load();
      expect(catalog.calls, ['popular 1', 'latest 1', 'latest 2', 'latest 3']);
      await feed.restart(query: ' rain ');
      expect(feed.matches.single.book.title, 'Found rain');
      expect(feed.order, SourceOrder.latest);
      await feed.restart();
      expect(feed.matches.single.book.title, 'latest 1');
      feed.close();
    },
  );
}
