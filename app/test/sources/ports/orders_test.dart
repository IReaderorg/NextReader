import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../port_fixtures.dart';
import '../extension_fixtures.dart';
import 'madara_fixtures.dart';
import 'public_fixtures.dart' as published;
import 'edition_fixtures.dart';

void main() {
  test('both supported JavaScript formats advertise the worker listings', () {
    final repository = Uri.parse(
      'https://publisher.example.org/scripts/index.json',
    );
    for (final raw in [lnReaderIndexEntry, bundleIndexEntry]) {
      final listing = decodeSources('[$raw]').extensions.single;
      final identity = ScriptIdentity(
        sha256: 'a' * 64,
        size: 1,
        url: listing.scriptUrl(repository),
        origins: ['https://reader.example.org'],
      );
      final source = Source.scripted(listing, identity, repository: repository);
      expect(source.orders, [SourceOrder.popular, SourceOrder.latest]);
    }
  });

  test('reviewed order choices use pinned endpoints and preserve installation identity', () async {
    final ordered = <String, List<String>>{
      'CoolNovel': ['/latest.html', '/popular.html', '/new_list.html'],
      'RoyalRoad': [
        for (final slug in [
          'latest-updates',
          'trending',
          'best-rated',
          'active-popular',
          'complete',
          'weekly-popular',
          'new-releases',
          'rising-stars',
          'writathon',
        ])
          '/fictions/$slug?page=1',
      ],
      'ScribbleHub': ['/series-ranking/?sort=1&order=4&pg=1', '/?pg=1'],
      'FreeWebNovel': [
        '/sort/latest-release',
        '/sort/most-popular',
        '/sort/latest-novel',
      ],
      'WbNovel': [
        for (final value in [
          'latest',
          'trending',
          'new-manga',
          'views',
          'rating',
        ])
          '/all-novel/page/1/?m_orderby=$value',
      ],
      'WebNovelSite': [
        '/novel-list/page/1/',
        for (final value in ['trending', 'new-manga', 'views', 'rating'])
          '/novel-list/page/1/?m_orderby=$value',
      ],
    };
    for (final index in [
      madaraIndex,
      published.catalogIndex,
      mtlIndex,
      freeIndex,
      wbNovel,
    ]) {
      for (final selected in decodeSources(index).sources) {
        final requests = <Uri>[];
        final catalog = HtmlCatalog(
          load: (uri, {source}) async {
            expect(identical(source, selected), isTrue);
            requests.add(uri);
            return '';
          },
        );
        final paths =
            ordered[selected.name] ??
            (index == madaraIndex
                ? [
                    for (final key in [
                      'latest',
                      'alphabet',
                      'trending',
                      'views',
                    ])
                      selected.browse!
                          .request('', 1)
                          .replaceFirst('=latest', '=$key'),
                  ]
                : index == mtlIndex
                ? [
                    '/novel-list/?orderby=date&order=desc&status=all&pg=1',
                    '/monthly-rank/page/1/',
                  ]
                : null);
        if (paths == null) continue;
        expect(selected.orders, hasLength(paths.length), reason: selected.name);
        await catalog.browse(selected, '', 1);
        await Future.wait(
          selected.orders.map(
            (order) => catalog.browseOrdered(selected, order, 1),
          ),
        );
        expect(requests.first, requests[1]);
        expect(
          requests.skip(1),
          paths.map(selected.base.resolve),
          reason: selected.name,
        );
        expect(selected.orders.toSet(), hasLength(paths.length));
      }
    }
  });

  test(
    'order selection rejects unsupported options without making requests',
    () async {
      final source = decodeSources('[$drama]').sources.single;
      expect(source.orders, isEmpty);
      final OrderedCatalog catalog = HtmlCatalog(
        load: (uri, {source}) async => fail('unexpected request'),
      );
      await expectLater(
        catalog.browseOrdered(source, SourceOrder.popular, 1),
        throwsA(isA<SourceFailure>()),
      );
    },
  );
}
