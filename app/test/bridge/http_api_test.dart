import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omnira/bridge/http/http_api.dart' as api;
import 'package:omnira/bridge/http/wire_models.dart' as wire;
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/sources/data/challenge_bridge_web.dart';
import 'package:omnira/features/sources/data/source_errors.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/webview_handoff.dart';

typedef _Call = ({String method, Map<String, dynamic> params});

api.HttpApiClient _client(
  Object? Function(_Call call) respond, {
  List<_Call>? log,
}) => api.HttpApiClient(
  baseUrl: 'http://127.0.0.1:8787',
  client: MockClient((request) async {
    expect(request.method, 'POST');
    expect(request.url.toString(), 'http://127.0.0.1:8787/rpc');
    expect(request.headers['content-type'], startsWith('application/json'));
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final call = (
      method: body['method'] as String,
      params: (body['params'] as Map).cast<String, dynamic>(),
    );
    log?.add(call);
    final result = respond(call);
    if (result is http.Response) return result;
    if (result is _Failure) {
      return http.Response(
        jsonEncode({'ok': false, 'error': result.message}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode({'ok': true, 'result': result}),
      200,
      headers: {'content-type': 'application/json'},
    );
  }),
);

final class _Failure {
  const _Failure(this.message);
  final String message;
}

void main() {
  test('repository reviews keep a single parent across legacy and partial responses', () async {
    const root = 'https://sources.example/index.json';
    const child = 'https://sources.example/manga-en/index.min.json';
    final requests = <_Call>[];
    final row = <String, dynamic>{
      'id': 'example.reader',
      'name': 'Reader',
      'release': 'a' * 64,
      'lang': 'en',
      'version': 1,
      'abi': 1,
      'nsfw': false,
      'origins': ['https://reader.example'],
      'coverOrigins': <String>[],
      'sha256': 'b' * 64,
      'description': '',
      'channel': 'stable',
      'dependencies': <String>[],
      'dependencyPlan': <Map<String, Object?>>[],
      'maintenance': 'unknown',
      'replacements': <String>[],
      'changelog': '',
      'screenshots': <String>[],
      'previous': false,
      'held': false,
      'compatible': true,
    };
    final response = <String, dynamic>{
      'name': 'Catalog',
      'channel': 'stable',
      'signed': false,
      'unchanged': false,
      'releases': [row],
    };
    api.configureHttpApi(_client((_) => response, log: requests));
    Future<wire.RepositoryReview> refresh() =>
        api.wasmRepositoryReview(dir: 'local-only', url: root, consent: true);
    final legacy = await refresh();
    expect(legacy.indexCount, 1);
    expect(legacy.partial, isFalse);
    expect(legacy.releases.single.cachedOnly, isFalse);
    expect(legacy.releases.single.childIndexUrl, isNull);
    response.addAll({'indexCount': 4, 'partial': true});
    row.addAll({
      'childIndexUrl': child,
      'release': '',
      'cachedOnly': true,
      'compatible': false,
    });
    final grouped = await refresh();
    expect(grouped.indexCount, 4);
    expect(grouped.partial, isTrue);
    expect(grouped.releases.single.cachedOnly, isTrue);
    expect(grouped.releases.single.childIndexUrl, child);
    expect(grouped.releases.single.release, isEmpty);
    expect(requests, hasLength(2));
    for (final request in requests) {
      expect(request.method, 'wasm_repository_review');
      expect(request.params, {'url': root, 'consent': true});
    }
  });

  test('plugin approvals bind exact bytes and versions without exposing device paths', () async {
    final requests = <_Call>[];
    final info = {
      'id': 'example.timer',
      'name': 'Timer',
      'kind': 'timer',
      'version': 1,
      'abi': 1,
      'author': 'Local',
      'description': 'Focus',
      'size': 3,
      'packageUrl': '',
      'sha256': 'a' * 64,
    };
    final item = {
      'info': info,
      'enabled': true,
      'selectionKey': 'b' * 64,
      'timer': [
        {'focusMinutes': 25, 'restMinutes': 5},
      ],
    };
    final library = {
      'revision': 3,
      'installed': [item],
    };
    api.configureHttpApi(
      _client(
        (call) => switch (call.method) {
          'plugin_inspect' => item,
          'plugin_catalog' => [info],
          _ => library,
        },
        log: requests,
      ),
    );
    const local = 'private-local-root';
    const url = 'https://repo.example.org/index.min.json';
    final rev = (await api.pluginList(dir: local)).revision;
    final file = Uint8List.fromList([1, 2, 3]);
    final preview = await api.pluginInspect(bytes: file);
    expect(preview.timer.single.focusMinutes, 25);
    final sha = preview.info.sha256;
    await api.pluginImport(
      consent: true,
      dir: local,
      bytes: file,
      sha256: sha,
      revision: rev,
    );
    final row = (await api.pluginCatalog(consent: true, url: url)).single;
    await api.pluginInstall(
      consent: true,
      dir: local,
      url: url,
      id: row.id,
      sha256: sha,
      revision: rev,
    );
    await api.pluginUpgrade(
      consent: true,
      dir: local,
      url: url,
      digests: [sha],
      revision: rev,
    );
    await api.pluginChange(
      consent: true,
      dir: local,
      id: row.id,
      action: 'disable',
      revision: rev,
    );
    expect(requests.map((call) => call.method), [
      'plugin_list',
      'plugin_inspect',
      'plugin_import',
      'plugin_catalog',
      'plugin_install',
      'plugin_upgrade',
      'plugin_change',
    ]);
    expect(requests[1].params, {'bytes': 'AQID'});
    expect(requests[2].params, {
      'bytes': 'AQID',
      'revision': 3,
      'sha256': sha,
      'consent': true,
    });
    for (final request in requests.skip(2)) {
      expect(request.params['consent'], isTrue);
      expect(request.params, isNot(contains('dir')));
    }
    expect(requests[4].params['sha256'], sha);
    expect(requests[5].params['digests'], [sha]);
    expect(requests.last.params['revision'], 3);
  });

  test('oversized reader photos never reach the local HTTP server', () async {
    final calls = <_Call>[];
    api.configureHttpApi(_client((_) => 'AQ==', log: calls));
    final bytes = Uint8List((4 << 20) + 1);
    final rejected = throwsA(
      isA<api.RpcFailure>().having((e) => e.message, 'error', 'paper.limit'),
    );
    await expectLater(api.readerPaperPrepare(bytes: bytes), rejected);
    await expectLater(api.readerPaperReplace(db: '', bytes: bytes), rejected);
    expect(calls, isEmpty);
  });

  test('a personal image cannot follow a server redirect', () async {
    bool? follows;
    api.configureHttpApi(
      api.HttpApiClient(
        baseUrl: 'http://localhost:8787',
        client: MockClient((request) async {
          follows = request.followRedirects;
          return http.Response(
            '{"ok":true,"result":"AQ=="}',
            307,
            headers: {'location': 'https://example.invalid/elsewhere'},
          );
        }),
      ),
    );
    await expectLater(
      api.readerPaperPrepare(bytes: Uint8List(1)),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.message,
          'error',
          'paper.unavailable',
        ),
      ),
    );
    expect(follows, isFalse);
  });

  test(
    'reader image responses stop when a chunk crosses the wire limit',
    () async {
      var consumed = 0;
      Stream<List<int>> excessive() async* {
        final chunk = Uint8List(1 << 20);
        for (var i = 0; i < 10; i++) {
          consumed++;
          yield chunk;
        }
      }

      api.configureHttpApi(
        api.HttpApiClient(
          baseUrl: 'http://127.0.0.1:8787',
          client: MockClient.streaming((request, body) async {
            await body.drain<void>();
            return http.StreamedResponse(excessive(), 200);
          }),
        ),
      );
      await expectLater(
        api.readerPaperRead(db: '', expected: 'r'),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.message,
            'error',
            'paper.limit',
          ),
        ),
      );
      expect(consumed, 6);
    },
  );

  test('reader paper never sends a private photo to a remote server', () async {
    for (final url in [
      'https://reader.example',
      'https://localhost.example',
      'http://127.0.0.1:8080/other',
      'http://127.0.0.1@reader.example',
      'http://user@localhost',
      'file:///local',
    ]) {
      api.configureHttpApi(
        api.HttpApiClient(
          baseUrl: url,
          client: MockClient((_) async => fail('unexpected upload')),
        ),
      );
      expect(api.readerPaperOrigin, isNull);
      for (final call in <Future<void> Function()>[
        () async {
          await api.readerPaperPrepare(bytes: Uint8List(3));
        },
        () async {
          await api.readerPaperSelection(db: 'unused');
        },
        () async {
          await api.readerPaperRead(db: 'unused', expected: 'old');
        },
        () async {
          await api.readerPaperReplace(db: 'unused', bytes: Uint8List(3));
        },
        () async {
          await api.readerPaperRemove(db: 'unused', expected: 'old');
        },
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<api.RpcFailure>().having(
              (e) => e.message,
              'error',
              'paper.unavailable',
            ),
          ),
        );
      }
    }
  });

  test(
    'reader paper binds local preview, save and removal to one revision',
    () async {
      final png = Uint8List.fromList([0, 1, 128, 255]);
      var calls = 0;
      final revision = '9' * 64;
      api.configureHttpApi(
        _client((call) {
          calls++;
          expect(call.params.containsKey('db'), isFalse);
          switch (call.method) {
            case 'reader_paper_selection':
              return null;
            case 'reader_paper_prepare':
              expect(call.params, {'bytes': base64Encode(png)});
              return base64Encode(png);
            case 'reader_paper_replace':
              expect(call.params, {
                'expected': null,
                'bytes': base64Encode(png),
              });
              return revision;
            case 'reader_paper_read':
              expect(call.params['expected'], revision);
              return base64Encode(png);
            case 'reader_paper_remove':
              expect(call.params['expected'], revision);
              return null;
            default:
              fail('unexpected call');
          }
        }),
      );
      expect(api.readerPaperOrigin, 'http://127.0.0.1:8787');
      expect(await api.readerPaperSelection(db: ''), isNull);
      final ready = await api.readerPaperPrepare(bytes: png);
      expect(ready, png);
      final current = await api.readerPaperReplace(db: '', bytes: ready);
      expect(await api.readerPaperRead(db: '', expected: current), png);
      await api.readerPaperRemove(db: '', expected: current);
      expect(calls, 5);
    },
  );

  test(
    'reader open carries a single coherent snapshot and no database path',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.method, 'open_reader_chapter');
          expect(call.params.keys, unorderedEquals(['id', 'index']));
          final index = call.params['index'] as int;
          return {
            'reading': {
              'title': 'Pier',
              'original': 'Boat',
              'display': 'Ferry',
            },
            'translation': index == 0 ? 'Fähre' : null,
            'translationUnavailable': index == 2,
          };
        }, log: calls),
      );
      for (var index = 0; index < 3; index++) {
        final page = await api.openReaderChapter(
          db: 'unused',
          id: 8,
          index: index,
        );
        expect(page.reading.original, 'Boat');
        expect(page.reading.display, 'Ferry');
        expect(page.translation, index == 0 ? 'Fähre' : null);
        expect(page.translationUnavailable, index == 2);
        expect(calls, hasLength(index + 1));
      }
    },
  );

  test(
    'preloading keeps entry state fresh without sending the chapter back',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client(
          (call) => switch (call.method) {
            'preload_reader_chapter' => {
              'identity': 'proof',
              'reading': {'title': 'Pier', 'original': 'Boat', 'display': null},
            },
            'open_preloaded_chapter' when call.params['identity'] == 'proof' =>
              {
                'position': null,
                'translation': 'Fähre',
                'translationUnavailable': false,
              },
            'open_preloaded_chapter' => null,
            _ => throw StateError(call.method),
          },
          log: calls,
        ),
      );
      const db = 'private.db';
      final staged = await api.preloadReaderChapter(db: db, id: 8, index: 2);
      expect(staged!.reading.original, 'Boat');
      expect(calls.single.params, {'id': 8, 'index': 2});
      final current = await api.openPreloadedChapter(
        db: db,
        id: 8,
        index: 2,
        identity: staged.identity,
      );
      expect(calls.last.params, {'id': 8, 'index': 2, 'identity': 'proof'});
      expect(current!.translation, 'Fähre');
      expect(current.translationUnavailable, isFalse);
      expect(
        await api.openPreloadedChapter(
          db: db,
          id: 8,
          index: 2,
          identity: 'old',
        ),
        isNull,
      );
    },
  );

  test(
    'only an older server without reader open can fall back to prose',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          if (call.method == 'read_prepared_chapter') {
            return {'title': 'Pier', 'original': 'Boat', 'display': null};
          }
          if (call.params['index'] == 0) {
            return const _Failure("unknown RPC method 'open_reader_chapter'");
          }
          return const _Failure('collection.busy');
        }, log: calls),
      );
      final first = await api.openReaderChapter(db: '', id: 8, index: 0);
      expect(first.reading.original, 'Boat');
      expect(first.translation, isNull);
      expect(first.translationUnavailable, isTrue);
      await expectLater(
        api.openReaderChapter(db: '', id: 8, index: 1),
        throwsA(isA<api.RpcFailure>()),
      );
      expect(calls.map((call) => call.method), [
        'open_reader_chapter',
        'read_prepared_chapter',
        'open_reader_chapter',
      ]);
    },
  );

  test(
    'illustrated chapters keep UTF-16 offsets and fetch only one pinned PNG',
    () async {
      final revision = '4' * 64;
      final calls = <_Call>[];
      final png = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          if (call.method == 'read_prepared_chapter') {
            return {
              'title': 'Harbor',
              'original': 'Ω🌊',
              'display': 'Sea',
              'images': {
                'revision': revision,
                'items': [
                  for (final sequence in [1, 4])
                    {
                      'sequence': sequence,
                      'offset': 3,
                      'preparedOffset': sequence == 1 ? 3 : null,
                      'alt': sequence == 1 ? 'Harbor' : null,
                      'width': 60,
                      'height': 90,
                      'bytes': png.length,
                    },
                ],
              },
            };
          }
          if (call.method == 'read_chapter_image') {
            expect(call.params, {
              'id': 42,
              'index': 7,
              'sequence': 4,
              'revision': revision,
            });
            return base64Encode(png);
          }
          fail('unrequested operation');
        }, log: calls),
      );
      const db = 'private-test-library';
      final chapter = await api.readPreparedChapter(db: db, id: 42, index: 7);
      final pages = chapter.images!;
      expect(pages.items.map((page) => page.sequence), [1, 4]);
      expect(pages.items.first.offset, chapter.original.length);
      expect(pages.items.first.preparedOffset, 3);
      expect(pages.items.last.preparedOffset, isNull);
      expect(pages.items.last.alt, isNull);
      expect(calls, hasLength(1));
      expect(
        await api.readChapterImage(
          db: db,
          id: 42,
          index: 7,
          sequence: pages.items.last.sequence,
          revision: pages.revision,
        ),
        png,
      );
      expect(calls, hasLength(2));
    },
  );

  test(
    'shelf assignment and removal use the reviewed selection and purpose',
    () async {
      final revision = 'a' * 64;
      final log = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          expect(call.params['bookIds'], [12, 14]);
          switch (call.method) {
            case 'review_shelf_filing':
              return {
                'categories': [
                  {'id': 4, 'name': 'Sea', 'memberCount': 1, 'checked': false},
                ],
                'revision': revision,
              };
            case 'change_shelf_categories_checked':
              expect(call.params['revision'], revision);
              expect(call.params['added'], [4]);
              expect(call.params['removed'], isEmpty);
              return const _Failure('shelf.stale');
            case 'unfile_shelf_checked':
              expect(call.params['revision'], revision);
              return null;
            default:
              throw StateError('Unexpected filing operation');
          }
        }, log: log),
      );
      const ids = [12, 14];
      final plan = await api.reviewShelfFiling(
        db: 'db',
        bookIds: ids,
        purpose: wire.FilingPurpose.change,
      );
      expect(plan.categories.single.memberCount, 1);
      expect(plan.revision, revision);
      expect(log.first.params['purpose'], 'change');
      await expectLater(
        api.changeShelfCategoriesChecked(
          db: 'db',
          bookIds: ids,
          added: [4],
          removed: [],
          revision: plan.revision,
        ),
        throwsA(
          isA<api.RpcFailure>().having((e) => e.message, 'code', 'shelf.stale'),
        ),
      );
      final before = await api.reviewShelfFiling(
        db: 'db',
        bookIds: ids,
        purpose: wire.FilingPurpose.unfile,
      );
      expect(log.last.params['purpose'], 'unfile');
      await api.unfileShelfChecked(
        db: 'db',
        bookIds: ids,
        revision: before.revision,
      );
      expect(log, hasLength(4));
    },
  );

  test(
    'position saves carry only the approved checkpoint and target',
    () async {
      final approved = 'a' * 64;
      final newer = 'b' * 64;
      final snapshot = {
        'chapter': 1,
        'chapterCount': 3,
        'lastRead': 123.25,
        'progress': .5,
        'revision': approved,
      };
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          switch (call.method) {
            case 'read_prepared_chapter':
              return {
                'title': 'First',
                'original': 'Paragraph',
                'display': null,
                if (call.params['index'] == 0) 'position': snapshot,
              };
            case 'reader_position':
              expect(call.params, {'id': 12});
              return snapshot;
            case 'set_position_checked':
              expect(call.params, {
                'id': 12,
                'index': 0,
                'progress': .75,
                'expectedRevision': approved,
              });
              return {
                'saved': false,
                'current': {...snapshot, 'revision': newer, 'progress': .875},
              };
            default:
              fail('unexpected operation');
          }
        }),
      );
      const db = 'private-test-library';
      final chapter = await api.readPreparedChapter(db: db, id: 12, index: 0);
      expect(chapter.position?.revision, approved);
      final legacy = await api.readPreparedChapter(db: db, id: 12, index: 1);
      expect(legacy.position, isNull);
      expect(legacy.images, isNull);
      final saved = await api.readerPosition(db: db, id: 12);
      expect(saved.lastRead, 123.25);
      final update = await api.setPositionChecked(
        db: db,
        id: 12,
        index: 0,
        progress: .75,
        expectedRevision: saved.revision,
      );
      expect(update.saved, isFalse);
      expect(update.current.revision, newer);
      expect(update.current.progress, .875);
    },
  );

  test(
    'only opaque server IDs reach an optional observer, even on failure',
    () async {
      final seen = <String>[];
      var code = 'token or private content';
      var success = true;
      final client = api.HttpApiClient(
        baseUrl: 'http://127.0.0.1:8787',
        onOperation: (id) {
          seen.add(id);
          throw StateError('observer');
        },
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'ok': success,
              'operationId': code,
              'result': 42,
              'error': 'diagnostics.busy',
            }),
            200,
          ),
        ),
      );
      expect(await client.call('library_diagnostics'), 42);
      expect(seen, isEmpty);
      code = '0123456789abcdef0123456789abcdef';
      expect(await client.call('library_diagnostics'), 42);
      success = false;
      await expectLater(
        client.call('library_diagnostics'),
        throwsA(isA<api.RpcFailure>()),
      );
      expect(seen, [code, code]);
    },
  );

  test('filter errors keep stable display reasons without provider data', () {
    for (final (code, expected) in [
      ('source.conflict', SourceIssue.changed),
      ('catalog.stale', SourceIssue.changed),
      ('source.invalid', SourceIssue.listUnavailable),
      ('catalog.limit', SourceIssue.catalogLimit),
      ('private fixture source.invalid', SourceIssue.unavailable),
    ]) {
      final failure = sourceAdapterFailure(SourceOperation.browse, code);
      expect(failure.issue, expected);
      expect(failure.toString(), isNot(contains('private fixture')));
    }
  });

  test(
    'filtered browsing sends the exact reviewed choice to the server',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          if (call.method == 'wasm_source_filters') {
            return [
              {
                'id': 'region',
                'label': 'Región',
                'options': ['Todos', 'تاریخی'],
              },
            ];
          }
          return {'books': <Object?>[], 'hasNextPage': true};
        }, log: calls),
      );
      final selection = wire.WasmSourceSelection(
        sourceId: 'fixture',
        expectedSha256: 'digest',
        expectedOrigins: const ['https://fixture.example.test'],
        expectedCoverOrigins: const [],
      );
      final fields = await api.wasmSourceFilters(
        dir: 'private',
        selection: selection,
      );
      expect(fields.single.label, 'Región');
      final result = await api.wasmSourceFilteredBooks(
        dir: 'private',
        selection: selection,
        listingId: null,
        query: 'Libro',
        page: 2,
        filters: [
          wire.WasmFilterValue(
            id: fields.single.id,
            value: fields.single.options.last,
          ),
        ],
      );
      expect(result.hasNextPage, isTrue);
      expect(calls.map((call) => call.method), [
        'wasm_source_filters',
        'wasm_source_filtered_books',
      ]);
      const reviewed = {
        'sourceId': 'fixture',
        'expectedSha256': 'digest',
        'expectedOrigins': ['https://fixture.example.test'],
        'expectedCoverOrigins': <String>[],
      };
      expect(calls.first.params, {'selection': reviewed});
      expect(calls.last.params, {
        'selection': reviewed,
        'listingId': null,
        'query': 'Libro',
        'page': 2,
        'filters': [
          {'id': 'region', 'value': 'تاریخی'},
        ],
      });
    },
  );

  test(
    'chapter health sends only the book and cursor and decodes issue metadata',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.method, 'chapter_health');
          if (call.params['start'] == 0) {
            return {
              'totalChapters': 68,
              'missingOffline': 1,
              'scannedChapters': 64,
              'nextIndex': 64,
              'issues': <Object>[],
            };
          }
          return {
            'totalChapters': 68,
            'missingOffline': 1,
            'scannedChapters': 3,
            'nextIndex': null,
            'issues': [
              {
                'index': 65,
                'title': 'Spring',
                'reason': 'tooShort',
                'wordCount': 3,
                'characterCount': 17,
                'canRepair': true,
              },
            ],
          };
        }, log: calls),
      );
      final first = await api.chapterHealth(
        db: 'private.sqlite3',
        id: 12,
        start: 0,
      );
      expect(first.nextIndex, 64);
      expect(first.issues, isEmpty);
      final page = await api.chapterHealth(
        db: 'private.sqlite3',
        id: 12,
        start: first.nextIndex!,
      );
      expect(calls.map((call) => call.params), [
        {'id': 12, 'start': 0},
        {'id': 12, 'start': 64},
      ]);
      expect(page.totalChapters, 68);
      expect(page.missingOffline, 1);
      expect(page.scannedChapters, 3);
      expect(page.nextIndex, isNull);
      final issue = page.issues.single;
      expect(issue.index, 65);
      expect(issue.title, 'Spring');
      expect(issue.reason, wire.ChapterHealthReason.tooShort);
      expect(issue.wordCount, 3);
      expect(issue.characterCount, 17);
      expect(issue.replacementCount, isNull);
      expect(issue.toJson()['reason'], 'tooShort');
      expect(issue.canRepair, isTrue);
      expect(issue.repairToken, isNull);
      final verified = wire.ChapterHealthFinding.fromJson({
        ...issue.toJson(),
        'repairToken': 'opaque',
      });
      expect(verified.repairToken, 'opaque');
    },
  );

  test('releasing idle connections never transmits a local path', () async {
    final calls = <_Call>[];
    api.configureHttpApi(_client((_) => null, log: calls));
    await api.releaseIdleLibrary(db: 'local.sqlite3');
    expect(calls.single.method, 'release_idle_library');
    expect(calls.single.params, isEmpty);
  });

  test(
    'listBooks calls list_books, omits db and decodes camelCase wire',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.method, 'list_books');
          expect(call.params, isEmpty);
          return [
            {
              'id': 7,
              'title': 'Lanterns',
              'author': 'M. Vale',
              'chapterCount': 12,
              'unread': 3,
              'downloaded': 2,
              'chapter': 5,
              'progress': 0.25,
              'hasCover': true,
              'favorite': false,
              'lastRead': 1700000000.5,
            },
          ];
        }, log: calls),
      );

      final books = await api.listBooks(db: 'server');
      expect(calls, hasLength(1));
      expect(books, hasLength(1));
      expect(books.single.id, 7);
      expect(books.single.chapterCount, 12);
      expect(books.single.hasCover, isTrue);
      expect(books.single.lastRead, closeTo(1700000000.5, 1e-6));
    },
  );

  test('catalog membership sends only identity keys and preserves null matches and lookup failures', () async {
    const source = 'fixture.demo';
    const book = 'https://fiction.example.org/volume';
    const chapter = '$book/winter';
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'linked_catalog');
        expect(
          call.params.keys,
          unorderedEquals(['sourceId', 'bookUrl', 'chapterUrl']),
        );
        expect(call.params['sourceId'], source);
        expect(call.params['bookUrl'], book);
        if (calls.length == 1) return null;
        if (calls.length == 4) return const _Failure('catalog.library');
        return {
          'book': {
            'id': 3,
            'title': 'Season',
            'author': 'Ada',
            'chapterCount': 3,
            'unread': 2,
            'downloaded': 1,
            'chapter': 2,
            'progress': .61,
            'hasCover': false,
            'favorite': false,
            'lastRead': 11.0,
          },
          'read': 1,
          'revision': 8,
          'ordinal': call.params['chapterUrl'] == chapter ? 2 : null,
        };
      }, log: calls),
    );
    Future<wire.CatalogLink?> lookup([String? key]) => api.linkedCatalog(
      db: 'private-library',
      sourceId: source,
      bookUrl: book,
      chapterUrl: key,
    );
    expect(await lookup(), isNull);
    final entry = await lookup();
    expect(
      (entry!.book.id, entry.read, entry.revision, entry.ordinal),
      (3, 1, 8, null),
    );
    final mapped = await lookup(chapter);
    expect(
      (mapped!.ordinal, mapped.book.progress, mapped.book.favorite),
      (2, .61, false),
    );
    expect(calls.last.params['chapterUrl'], chapter);
    await expectLater(
      lookup(),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.message,
          'code',
          'catalog.library',
        ),
      ),
    );
  });

  test('catalog add ignores the client database and distinguishes conflicts from saved books', () async {
    const details = wire.LinkedDetails(
      sourceId: 'fixture.demo',
      bookUrl: 'https://fiction.example.org/volume',
      title: 'Summer',
      author: 'Ada',
      synopsis: '',
      chapters: [
        wire.LinkedChapter(
          title: 'Part',
          url: 'https://fiction.example.org/one',
        ),
      ],
    );
    var calls = 0;
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'add_source_book');
        expect(call.params.keys, ['details']);
        expect(call.params['details'], details.toJson());
        if (++calls == 2) return null;
        return {
          'id': 3,
          'title': 'Summer',
          'author': 'Ada',
          'chapterCount': 1,
          'unread': 1,
          'downloaded': 0,
          'chapter': 0,
          'progress': 0.0,
          'hasCover': false,
          'favorite': false,
          'lastRead': 0.0,
        };
      }),
    );
    expect(
      (await api.addSourceBook(db: 'private-library', details: details))?.id,
      3,
    );
    expect(
      await api.addSourceBook(db: 'private-library', details: details),
      isNull,
    );
  });

  test('saveBook sends chapter maps and returns the saved summary', () async {
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'save_book');
        expect(call.params['title'], 'Lanterns');
        expect(call.params['author'], 'M. Vale');
        expect(call.params['chapters'], [
          {'title': 'Chapter 1', 'text': 'Hello'},
        ]);
        return {
          'id': 1,
          'title': 'Lanterns',
          'author': 'M. Vale',
          'chapterCount': 1,
          'unread': 1,
          'downloaded': 0,
          'chapter': 0,
          'progress': 0.0,
          'hasCover': false,
          'favorite': false,
          'lastRead': 0.0,
        };
      }),
    );

    final saved = await api.saveBook(
      db: 'server',
      title: 'Lanterns',
      author: 'M. Vale',
      chapters: const [wire.Chapter(title: 'Chapter 1', text: 'Hello')],
    );
    expect(saved.id, 1);
    expect(saved.chapterCount, 1);
  });

  test('catalog forwards the digest once without a directory and preserves the challenge', () async {
    const marker =
        'OMNIRA_WEBVIEW_REQUIRED:{"url":"https://fixture.example.test/check"}';
    const book = 'https://fixture.example.test/book';
    final digest = List.filled(64, 'a').join();
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'wasm_source_catalog');
        expect(call.params, {
          'sourceId': 'fixture',
          'expectedSha256': digest,
          'bookKey': book,
        });
        return switch (calls.length) {
          1 => {
            'info': {
              'key': book,
              'title': 'Harbor',
              'author': null,
              'description': 'Summary',
              'coverUrl': null,
              'status': 'Ongoing',
              'genres': <String>[],
            },
            'publicationStatus': 1,
            'chapters': [
              {'title': 'One', 'url': '$book/1'},
            ],
          },
          2 => const _Failure('catalog.limit'),
          _ => const _Failure(marker),
        };
      }, log: calls),
    );
    Future<wire.WasmSourceCatalog> load() => api.wasmSourceCatalog(
      dir: 'local-only',
      sourceId: 'fixture',
      expectedSha256: digest,
      bookKey: book,
    );
    final catalog = await load();
    expect(calls, hasLength(1));
    expect(catalog.info.title, 'Harbor');
    expect(catalog.publicationStatus, 1);
    expect(catalog.chapters.single.url, '$book/1');
    await expectLater(
      load(),
      throwsA(
        isA<api.RpcFailure>().having((e) => e.message, 'code', 'catalog.limit'),
      ),
    );
    await expectLater(
      load(),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => WebViewChallengeRequest.tryParse(e)?.host,
          'challenge',
          'fixture.example.test',
        ),
      ),
    );
  });

  test(
    'browser handoff binds a single receipt and never retries unbound',
    () async {
      const address = 'https://fixture.example.test/login';
      const receipt = 'aa991122334455667788990011223344';
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          if (call.method == 'wasm_source_begin_webview') return receipt;
          return const _Failure('source.conflict');
        }, log: calls),
      );
      final ticket = await api.wasmSourceBeginWebview(
        dir: 'local-only',
        sourceId: 'fixture',
        url: address,
      );
      expect(ticket, receipt);
      await expectLater(
        api.wasmSourceCacheWebviewChecked(
          dir: 'local-only',
          sourceId: 'fixture',
          url: address,
          finalUrl: address,
          body: '<p>fixture</p>',
          cookies: const [],
          receipt: ticket,
        ),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.message,
            'code',
            'source.conflict',
          ),
        ),
      );
      expect(calls.map((call) => call.method), [
        'wasm_source_begin_webview',
        'wasm_source_cache_webview_checked',
      ]);
      expect(calls.first.params, {'sourceId': 'fixture', 'url': address});
      expect(calls.last.params, {
        'sourceId': 'fixture',
        'url': address,
        'finalUrl': address,
        'body': '<p>fixture</p>',
        'cookies': <Object?>[],
        'receipt': receipt,
      });
    },
  );

  test('engine errors keep their raw message and challenge marker', () async {
    const message =
        'Cloudflare challenge on https://freewebnovel.com/sort/most-popular '
        'requires WebView verification: OMNIRA_WEBVIEW_REQUIRED:'
        '{"url":"https://freewebnovel.com/sort/most-popular","wait_selector":null,"timeout_ms":null}';
    api.configureHttpApi(_client((call) => const _Failure(message)));

    Object? caught;
    try {
      await api.wasmSourceBookList(
        dir: 'server',
        sourceId: 'org.omnira.en.freewebnovel',
        listingId: 'popular',
        page: 1,
      );
    } catch (error) {
      caught = error;
    }
    expect(caught, isA<api.RpcFailure>());
    expect(caught.toString(), message);
    final request = WebViewChallengeRequest.tryParse(caught);
    expect(request, isNotNull);
    expect(request!.host, 'freewebnovel.com');
  });

  test('binary values travel as base64', () async {
    final wasm = Uint8List.fromList([0, 97, 115, 109, 1, 2, 3]);
    api.configureHttpApi(
      _client((call) {
        switch (call.method) {
          case 'wasm_install_from_bytes':
            expect(call.params['wasmBytes'], base64Encode(wasm));
            expect(call.params['approvedOrigins'], ['https://example.test']);
            return {
              'id': 'org.example.test',
              'name': 'Example',
              'lang': 'en',
              'version': 1,
              'abi': 1,
              'nsfw': false,
              'enabled': true,
              'sha256': 'abc',
              'approvedOrigins': ['https://example.test'],
              'coverOrigins': <String>[],
              'repositoryUrl': null,
              'description': 'Test source',
            };
          case 'cover':
            return null;
          case 'wasm_source_fetch_cover':
            return base64Encode([137, 80, 78, 71]);
          case 'backup_library':
            return base64Encode(utf8.encode('backup-bytes'));
          default:
            throw StateError('unexpected method ${call.method}');
        }
      }),
    );

    final installed = await api.wasmInstallFromBytes(
      dir: 'server',
      wasmBytes: wasm,
      approvedOrigins: const ['https://example.test'],
      coverOrigins: const [],
    );
    expect(installed.approvedOrigins, ['https://example.test']);
    expect(installed.repositoryUrl, isNull);

    expect(await api.cover(db: 'server', id: 1), isNull);
    expect(
      await api.wasmSourceFetchCover(
        dir: 'server',
        sourceId: installed.id,
        url: 'https://example.test/cover.png',
      ),
      [137, 80, 78, 71],
    );
    expect(await api.backupLibrary(db: 'server'), utf8.encode('backup-bytes'));
  });

  test('checked file and upload restores require their preview on distinct methods', () async {
    final log = <_Call>[];
    final id = 'c' * 64;
    const report = {
      'added': 1,
      'duplicates': 0,
      'unavailable': 0,
      'quotes': 3,
      'reviews': 0,
      'translations': 0,
      'warnings': <Object>[],
    };
    api.configureHttpApi(
      _client((call) {
        final upload = call.method.endsWith('_upload');
        final checked = call.method.startsWith('restore_backup_checked');
        expect(call.params, {
          if (upload) ...{
            'data': base64Encode([1, 2]),
            'name': 'archive.nrb',
          } else
            'path': 'private.nrb',
          if (checked) 'previewId': id,
        });
        if (!checked) return {'report': report, 'previewId': id};
        return upload ? const _Failure('restore.stale') : report;
      }, log: log),
    );
    final file = await api.restoreBackupPreview(
      db: 'server',
      path: 'private.nrb',
    );
    expect(file.report.quotes, 3);
    expect(file.previewId, id);
    expect(
      (await api.restoreBackupChecked(
        db: 'server',
        path: 'private.nrb',
        previewId: file.previewId,
      )).added,
      1,
    );
    final memory = await api.restoreBackupPreviewUpload(
      db: 'server',
      name: 'archive.nrb',
      bytes: [1, 2],
    );
    await expectLater(
      api.restoreBackupCheckedUpload(
        db: 'server',
        name: 'archive.nrb',
        bytes: [1, 2],
        previewId: memory.previewId,
      ),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.message,
          'stable code',
          'restore.stale',
        ),
      ),
    );
    expect(log.map((call) => call.method), [
      'restore_backup_preview',
      'restore_backup_checked',
      'restore_backup_preview_upload',
      'restore_backup_checked_upload',
    ]);
  });

  test(
    'legacy text recovery sends only the selected input and reviewed decision',
    () async {
      final log = <_Call>[];
      final id = 'a' * 64;
      api.configureHttpApi(
        _client((call) {
          final upload = call.method.endsWith('_upload');
          final checked = call.method.startsWith('recover_legacy_checked');
          expect(call.params, {
            if (upload) ...{
              'data': base64Encode([3, 4]),
              'name': 'input.pb',
            } else
              'path': 'legacy.gz',
            if (checked) 'previewId': id,
          });
          if (checked && upload) return const _Failure('restore.stale');
          return {'books': 1, 'chapters': 2, 'previewId': id};
        }, log: log),
      );
      final plan = await api.recoverLegacyPreview(
        db: 'server',
        path: 'legacy.gz',
      );
      expect(plan.chapters, 2);
      final saved = await api.recoverLegacyChecked(
        db: 'server',
        path: 'legacy.gz',
        previewId: plan.previewId,
      );
      expect(saved.books, 1);
      final upload = await api.recoverLegacyPreviewUpload(
        db: 'server',
        name: 'input.pb',
        bytes: [3, 4],
      );
      await expectLater(
        api.recoverLegacyCheckedUpload(
          db: 'server',
          name: 'input.pb',
          bytes: [3, 4],
          previewId: upload.previewId,
        ),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.message,
            'stable code',
            'restore.stale',
          ),
        ),
      );
      expect(log.map((call) => call.method), [
        'recover_legacy_preview',
        'recover_legacy_checked',
        'recover_legacy_preview_upload',
        'recover_legacy_checked_upload',
      ]);
    },
  );

  test('upload helpers send name and base64 payload', () async {
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'restore_backup_upload');
        expect(call.params['name'], 'Omnira.nrb');
        expect(call.params['data'], base64Encode([1, 2, 3]));
        expect(call.params['apply'], false);
        return {
          'added': 0,
          'duplicates': 2,
          'unavailable': 0,
          'quotes': 17,
          'reviews': 3,
          'translations': 1,
          'warnings': [
            {'kind': 'categoryRules', 'count': 12},
            {'kind': 'importGoals', 'count': 0},
          ],
        };
      }),
    );

    final report = await api.restoreBackupUpload(
      db: 'server',
      name: 'Omnira.nrb',
      bytes: [1, 2, 3],
      apply: false,
    );
    expect(report.duplicates, 2);
    expect(report.quotes, 17);
    expect(report.reviews, 3);
    expect(report.translations, 1);
    expect(report.warnings.first.kind, wire.RestoreNoticeKind.categoryRules);
    expect(report.warnings.first.count, 12);
    expect(report.warnings.last.kind, wire.RestoreNoticeKind.importGoals);
  });

  test(
    'unreachable server and malformed responses become api.RpcFailure',
    () async {
      final offline = api.HttpApiClient(
        baseUrl: 'http://127.0.0.1:9',
        client: MockClient((_) async => throw const SocketFailure()),
      );
      await expectLater(
        offline.call('list_books'),
        throwsA(
          isA<api.RpcFailure>().having(
            (error) => error.toString(),
            'message',
            contains('Cannot reach the Omnira server at http://127.0.0.1:9'),
          ),
        ),
      );

      final garbage = api.HttpApiClient(
        baseUrl: 'http://127.0.0.1:8787',
        client: MockClient(
          (_) async => http.Response('<html>oops</html>', 500),
        ),
      );
      await expectLater(
        garbage.call('list_books'),
        throwsA(
          isA<api.RpcFailure>().having(
            (error) => error.toString(),
            'message',
            contains('invalid response (HTTP 500)'),
          ),
        ),
      );
    },
  );

  test('wire models round-trip nested and typed-list fields', () {
    final statistics = wire.ReadingStatistics.fromJson({
      'today': 20,
      'totalSeconds': 3600,
      'listeningSeconds': 60,
      'todaySeconds': 120,
      'weekSeconds': 600,
      'monthSeconds': 900,
      'chapters': 4,
      'books': 2,
      'words': 5000,
      'wordsPerMinute': 250,
      'sessions': 6,
      'activeDays': 3,
      'currentStreak': 2,
      'longestStreak': 5,
      'lastDay': 20,
      'goals': {
        'dailyMinutes': 30,
        'weeklyMinutes': 120,
        'monthlyMinutes': 600,
      },
      'days': [
        {
          'day': 20,
          'seconds': 120,
          'listeningSeconds': 0,
          'chapters': 1,
          'books': 1,
          'sessions': 1,
        },
      ],
    });
    expect(statistics.goals.dailyMinutes, 30);
    expect(statistics.insights, isNull);
    final extended = wire.ReadingStatistics.fromJson({
      ...statistics.toJson(),
      'insights': {
        'level': 1,
        'rank': 'apprentice',
        'xp': 120,
        'levelCurrent': 120,
        'levelTarget': 250,
        'buddy': 'minutesLeft',
        'remainingMinutes': 28,
        'visualSeconds': 3540,
        'listeningSeconds': 60,
        'visualPercent': 98,
        'listeningPercent': 2,
        'averageDailySeconds': 1200,
        'averageSessionSeconds': 600,
        'unlockedBadges': 1,
        'badges': [
          {
            'id': 'first_chapter',
            'unit': 'chapter',
            'current': 4,
            'target': 1,
            'unlocked': true,
          },
        ],
      },
    });
    expect(extended.insights?.rank, wire.ReadingRank.apprentice);
    expect(extended.insights?.buddy, wire.ReadingPrompt.minutesLeft);
    expect(extended.insights?.badges.single.unit, wire.BadgeUnit.chapter);
    expect(extended.insights?.badges.single.unlocked, isTrue);
    expect(statistics.days.single.listeningSeconds, 0);
    expect(statistics.toJson()['goals'], {
      'dailyMinutes': 30,
      'weeklyMinutes': 120,
      'monthlyMinutes': 600,
    });

    final state = wire.LinkedState.fromJson({
      'details': {
        'sourceId': 'org.example.test',
        'bookUrl': 'https://example.test/book/1',
        'title': 'Lanterns',
        'author': 'M. Vale',
        'synopsis': 'A quiet novel.',
        'chapters': [
          {'title': 'Chapter 1', 'url': 'https://example.test/chapter/1'},
        ],
      },
      'ordinals': [3, 4],
      'revision': 2,
    });
    expect(state.ordinals, isA<Uint32List>());
    expect(state.ordinals.toList(), [3, 4]);
    expect(state.toJson()['ordinals'], [3, 4]);
    expect(
      wire.WasmChapterPage.fromJson({
        'chapters': [
          {'key': 'k', 'title': 'Chapter 1', 'number': 1, 'dateUpload': 1700},
        ],
        'hasNextPage': false,
      }).chapters.single.dateUpload,
      1700,
    );
  });

  test(
    'verification in a browser keeps private request data out of errors',
    () async {
      final bridge = createChallengeBridge();
      await expectLater(
        bridge.solveChallenge(
          const WebViewChallengeRequest(
            url:
                'https://fixture.example.test/private-path?token=private-value',
          ),
        ),
        throwsA(
          isA<SourceFailure>()
              .having(
                (error) => error.issue,
                'issue',
                SourceIssue.nativeVerification,
              )
              .having(
                (error) => error.operation,
                'operation',
                SourceOperation.verify,
              )
              .having(
                (error) => error.toString(),
                'summary',
                isNot(contains('private-')),
              ),
        ),
      );
    },
  );

  test('source and lock failures retain typed RPC causes without displaying payloads', () async {
    const privateText =
        'private-cookie https://fixture.example.test/book?token=private-value';
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((_) => const _Failure(privateText), log: calls),
    );
    try {
      await api.wasmSourceGetSettings(dir: 'native-only', sourceId: 'fixture');
      fail('Expected refusal');
    } on api.RpcFailure catch (error) {
      final failure = sourceAdapterFailure(SourceOperation.readSettings, error);
      expect(failure.issue, SourceIssue.settingsRead);
      expect(failure.operation, SourceOperation.readSettings);
      expect(failure.cause, same(error));
      expect(failure.toString(), isNot(contains('private-')));
    }
    await expectLater(
      LockFailure.guard(
        LockOperation.verify,
        () => api.verifyLockSecret(secret: 'synthetic', verifier: 'fixture'),
      ),
      throwsA(
        isA<LockFailure>()
            .having((e) => e.issue, 'issue', LockIssue.verify)
            .having((e) => e.operation, 'operation', LockOperation.verify)
            .having((e) => e.cause, 'cause', isA<api.RpcFailure>())
            .having(
              (e) => e.toString(),
              'summary',
              isNot(contains('private-')),
            ),
      ),
    );
    expect(calls.map((call) => call.method), [
      'wasm_source_get_settings',
      'verify_lock_secret',
    ]);
  });

  test('server platform RPCs round-trip vault and storage', () async {
    final calls = <Map<String, dynamic>>[];
    api.configureHttpApi(
      api.HttpApiClient(
        baseUrl: 'http://127.0.0.1:8787',
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          calls.add(body);
          final method = body['method'] as String;
          final result = switch (method) {
            'vault_read' => 'stored-secret',
            'vault_replace' => null,
            'storage_backup_dir' => {'id': 'C:/backups', 'label': 'backups'},
            'storage_write_backup' => 'C:/backups/Omnira-2026-12-18T120000.nrb',
            _ => throw StateError('unexpected $method'),
          };
          return http.Response(jsonEncode({'ok': true, 'result': result}), 200);
        }),
      ),
    );

    expect(
      await api.vaultRead(namespace: 'omnira_lock', key: 'pin'),
      'stored-secret',
    );
    await api.vaultReplace(namespace: 'omnira_lock', key: 'pin', value: 'hash');
    final dir = await api.storageBackupDir();
    expect(dir.label, 'backups');
    expect(
      await api.storageWriteBackup(
        name: 'Omnira-2026-12-18T120000.nrb',
        data: [9, 8],
      ),
      contains('Omnira-2026-12-18T120000.nrb'),
    );
    expect(calls.map((c) => c['method']), [
      'vault_read',
      'vault_replace',
      'storage_backup_dir',
      'storage_write_backup',
    ]);
  });

  test('server preferences RPCs preserve Dart types', () async {
    final store = <String, Map<String, dynamic>>{};
    api.configureHttpApi(
      api.HttpApiClient(
        baseUrl: 'http://127.0.0.1:8787',
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final method = body['method'] as String;
          final params = body['params'] as Map<String, dynamic>;
          Object? result;
          switch (method) {
            case 'prefs_set':
              store[params['key'] as String] = {
                'type': params['valueType'],
                'value': params['value'],
              };
            case 'prefs_get_all':
              result = store;
            case 'prefs_remove':
              store.remove(params['key']);
            case 'prefs_clear':
              store.clear();
          }
          return http.Response(jsonEncode({'ok': true, 'result': result}), 200);
        }),
      ),
    );

    await api.prefsSet(key: 'flutter.a', valueType: 'Bool', value: true);
    await api.prefsSet(key: 'flutter.b', valueType: 'Int', value: 3);
    await api.prefsSet(key: 'flutter.c', valueType: 'Double', value: 1.5);
    await api.prefsSet(key: 'flutter.d', valueType: 'String', value: 'hi');
    await api.prefsSet(
      key: 'flutter.e',
      valueType: 'StringList',
      value: ['x', 'y'],
    );
    final loaded = await api.prefsGetAll();
    expect(loaded['flutter.a'], isTrue);
    expect(loaded['flutter.b'], 3);
    expect(loaded['flutter.c'], 1.5);
    expect(loaded['flutter.d'], 'hi');
    expect(loaded['flutter.e'], ['x', 'y']);

    await api.prefsRemove(key: 'flutter.b');
    expect((await api.prefsGetAll()).containsKey('flutter.b'), isFalse);
    await api.prefsClear(prefix: 'flutter.');
    expect(await api.prefsGetAll(), isEmpty);
  });

  test('translation RPCs keep the database on the server and return typed summaries', () async {
    const entry = wire.TranslationRecord(
      bookId: 42,
      chapterIndex: 1,
      title: 'Chapter 2',
      sourceLang: 'auto',
      targetLang: 'en',
      sourceHash: '',
      text: 'Translated text',
      updatedAtMs: 1700000000123,
    );
    Map<String, dynamic>? stored;
    api.configureHttpApi(
      _client((call) {
        final params = call.params;
        expect(params, isNot(contains('db')));
        switch (call.method) {
          case 'translation_save':
            expect(params['original'], 'Original text');
            stored = {
              ...params['entry'] as Map<String, dynamic>,
              'sourceHash': 'verified',
            };
            return null;
          case 'translation_get':
            expect(params, {'bookId': 42, 'chapterIndex': 1, 'matching': true});
            return stored;
          case 'translation_list':
          case 'translation_page':
            expect(params, {
              'bookId': 42,
              if (call.method == 'translation_page') ...{
                'offset': 20,
                'limit': 10,
                'inspectStored': true,
              },
            });
            return [
              Map<String, dynamic>.from(stored!)
                ..remove('text')
                ..remove('sourceHash')
                ..['charCount'] = 15,
            ];
          case 'translation_delete':
            expect(params, {'bookId': 42, 'chapterIndex': 1});
            stored = null;
            return null;
        }
        throw StateError('Unexpected request');
      }),
    );
    const db = 'ignored';
    await api.translationSave(db: db, entry: entry, original: 'Original text');
    Future<wire.TranslationRecord?> get() =>
        api.translationGet(db: db, bookId: 42, chapterIndex: 1, matching: true);
    final loaded = await get();
    expect(loaded?.text, entry.text);
    expect(loaded?.sourceHash, 'verified');
    final list = await api.translationList(db: db, bookId: 42);
    final page = await api.translationPage(
      db: db,
      bookId: 42,
      offset: 20,
      limit: 10,
      inspectStored: true,
    );
    expect(page.single.charCount, list.single.charCount);
    expect(list.single.charCount, 15);
    expect(list.single.updatedAtMs, 1700000000123);
    await api.translationDelete(db: db, bookId: 42, chapterIndex: 1);
    expect(await get(), isNull);
  });

  test('review RPCs distinguish book reviews and chapter zero, and count without loading bodies', () async {
    const db = 'local-only';
    const chapter = wire.ReviewRecord(
      bookId: 12,
      chapterIndex: 0,
      rating: 5,
      title: 'First',
      body: 'The pier',
      spoiler: false,
      updatedAtUs: 1797552000123456,
    );
    api.configureHttpApi(
      _client((call) {
        final params = call.params;
        expect(params, isNot(contains('db')));
        switch (call.method) {
          case 'review_get':
            expect(params['bookId'], 12);
            return params['chapterIndex'] == 0 ? chapter.toJson() : null;
          case 'chapter_reviews':
            expect(params, {'bookId': 12});
            return [chapter.toJson()];
          case 'chapter_review_count':
            expect(params, {'bookId': 12});
            return 1;
          case 'review_save':
            expect(params['entry'], chapter.toJson());
            return null;
          case 'review_delete':
            expect(params, {'bookId': 12, 'chapterIndex': 0});
            return null;
        }
        throw StateError('Unexpected request');
      }),
    );
    await api.reviewSave(db: db, entry: chapter);
    expect(await api.reviewGet(db: db, bookId: 12), isNull);
    final first = await api.reviewGet(db: db, bookId: 12, chapterIndex: 0);
    expect(first?.updatedAtUs, chapter.updatedAtUs);
    expect(await api.chapterReviewCount(db: db, bookId: 12), 1);
    expect(
      (await api.chapterReviews(db: db, bookId: 12)).single.body,
      chapter.body,
    );
    await api.reviewDelete(db: db, bookId: 12, chapterIndex: 0);
  });

  test(
    'quote RPCs preserve style, colors and the revision of a card',
    () async {
      const db = 'local-only';
      const quote = wire.QuoteRecord(
        id: 'q1',
        createdAtMs: 1,
        updatedAtMs: 1700000000123,
        style: wire.QuoteStyle.ocean,
        text: 'Light',
        bookTitle: 'SÉANCE',
        author: '',
        chapterTitle: 'First',
      );
      final revision = {'id': quote.id, 'updatedAtMs': quote.updatedAtMs};
      api.configureHttpApi(
        _client((call) {
          final params = call.params;
          expect(params, isNot(contains('db')));
          switch (call.method) {
            case 'quote_count':
              return 1;
            case 'quote_list':
              expect(params, {'query': 'séa'});
              return [quote.toJson()];
            case 'quote_page':
              final includeText = params['includeText'] == true;
              expect(params, {
                'query': includeText ? 'séa' : null,
                'includeText': includeText,
                'offset': 2,
                'limit': 1,
              });
              return [
                if (includeText)
                  quote.toJson()
                else
                  {...revision, 'createdAtMs': 1, 'style': 'ocean'},
              ];
            case 'quote_save':
              expect(params['entry'], quote.toJson());
              expect((params['entry'] as Map)['style'], 'ocean');
              return quote.toJson();
            case 'quote_exports':
              expect(params, {
                ...revision,
                'background': 0xff0d2538,
                'foreground': 1,
                'accent': 2,
              });
              return {'plain': 'Light', 'markdown': '> Light', 'svg': '<svg/>'};
            case 'quote_delete':
              expect(params, revision);
              return null;
          }
          throw StateError('Unexpected request');
        }),
      );
      expect(
        (await api.quoteSave(db: db, entry: quote)).style,
        wire.QuoteStyle.ocean,
      );
      expect(await api.quoteCount(db: db), 1);
      final saved = (await api.quoteList(db: db, query: 'séa')).single;
      expect(saved.updatedAtMs, quote.updatedAtMs);
      final metadata = (await api.quotePage(
        db: db,
        includeText: false,
        offset: 2,
        limit: 1,
      )).single;
      expect(metadata.id, saved.id);
      expect(metadata.style, wire.QuoteStyle.ocean);
      expect(metadata.updatedAtMs, quote.updatedAtMs);
      expect(metadata.text, isNull);
      expect(metadata.author, isNull);
      expect(metadata.bookTitle, isNull);
      expect(metadata.chapterTitle, isNull);
      final full = (await api.quotePage(
        db: db,
        query: 'séa',
        includeText: true,
        offset: 2,
        limit: 1,
      )).single;
      expect(full.text, quote.text);
      expect(full.bookTitle, quote.bookTitle);
      expect(full.author, isEmpty);
      final card = await api.quoteExports(
        db: db,
        id: saved.id,
        updatedAtMs: saved.updatedAtMs,
        background: 0xff0d2538,
        foreground: 1,
        accent: 2,
      );
      expect(card.markdown, '> Light');
      await api.quoteDelete(
        db: db,
        id: saved.id,
        updatedAtMs: saved.updatedAtMs,
      );
    },
  );

  test(
    'category operations use typed counts, revisions and one apply call',
    () async {
      const db = 'private';
      const rule = wire.CategoryRuleRecord(
        id: 'r1',
        categoryId: 42,
        kind: wire.CategoryRuleKind.authorContains,
        value: 'River',
        enabled: true,
        updatedAtMs: 1700000000123,
      );
      var applies = 0;
      api.configureHttpApi(
        _client((call) {
          expect(call.params, isNot(contains('db')));
          switch (call.method) {
            case 'category_overview':
              expect(call.params, {'bookId': 6});
              return {
                'categories': [
                  {'id': 42, 'name': 'Port', 'memberCount': 2, 'checked': true},
                ],
                'rules': [rule.toJson()],
                'smart': {
                  'inProgress': 4,
                  'unread': 8,
                  'downloaded': 3,
                  'finished': 2,
                  'favorites': 1,
                  'uncategorized': 5,
                },
              };
            case 'category_page':
              expect(call.params, {'bookId': 6, 'offset': 3, 'limit': 1});
              return [
                {'id': 42, 'name': 'Port', 'memberCount': 2, 'checked': true},
              ];
            case 'category_rule_page':
              expect(call.params, {'offset': 3, 'limit': 1});
              return [rule.toJson()];
            case 'preview_category_rules':
              expect(call.params, isEmpty);
              return {'assigned': 10000, 'rulesEvaluated': 3};
            case 'category_rule_save':
              expect(call.params, {'entry': rule.toJson()});
              return rule.toJson();
            case 'category_rule_delete':
              expect(call.params, {
                'id': rule.id,
                'updatedAtMs': rule.updatedAtMs,
              });
              return null;
            case 'apply_category_rules':
              expect(call.params, isEmpty);
              applies++;
              return {'assigned': 10000, 'rulesEvaluated': 3};
          }
          throw StateError('Unexpected category request');
        }),
      );
      final summary = await api.categoryOverview(db: db, bookId: 6);
      expect(summary.categories.single.memberCount, 2);
      expect(summary.categories.single.checked, isTrue);
      expect(summary.smart.inProgress, 4);
      expect(summary.rules.single.kind, wire.CategoryRuleKind.authorContains);
      final category = (await api.categoryPage(
        db: db,
        bookId: 6,
        offset: 3,
        limit: 1,
      )).single;
      expect(category.checked, isTrue);
      expect(category.memberCount, 2);
      final rules = await api.categoryRulePage(db: db, offset: 3, limit: 1);
      expect(rules.single.categoryId, category.id);
      expect(rules.single.kind, wire.CategoryRuleKind.authorContains);
      final preview = await api.previewCategoryRules(db: db);
      expect(preview.assigned, 10000);
      expect(preview.rulesEvaluated, 3);
      expect(applies, 0);
      final saved = await api.categoryRuleSave(
        db: db,
        entry: summary.rules.single,
      );
      final result = await api.applyCategoryRules(db: db);
      expect(result.assigned, 10000);
      expect(result.rulesEvaluated, 3);
      expect(applies, 1);
      await api.categoryRuleDelete(
        db: db,
        id: saved.id,
        updatedAtMs: saved.updatedAtMs,
      );
    },
  );

  test(
    'shelf query scopes pages and mixed membership use the server database',
    () async {
      const db = 'ignored';
      const query = wire.ShelfQuery(
        order: wire.ShelfOrder.title,
        ascending: true,
        filters: [
          wire.ShelfConstraint(
            filter: wire.ShelfFilter.inProgress,
            include: false,
          ),
        ],
        category: -2,
        search: null,
        showAll: true,
        showSmart: true,
        hideCategorized: true,
        limit: 1,
      );
      final book = {
        'id': 9,
        'title': 'Atlas',
        'author': 'River',
        'chapterCount': 1,
        'unread': 1,
        'downloaded': 1,
        'chapter': 0,
        'progress': 0,
        'hasCover': false,
        'favorite': false,
        'lastRead': 0,
      };
      final second = {
        ...book,
        'id': 7,
        'title': 'Pier',
        'lastRead': 124,
        'shelf': {
          'isLocal': false,
          'sourceId': 'org.omnira.testsource',
          'sourceLanguage': 'EN',
          'fetchedAt': 44,
          'lastUpdated': 22.75,
          'publicationStatus': 2,
        },
      };
      api.configureHttpApi(
        _client((call) {
          switch (call.method) {
            case 'shelf_query':
              expect(call.params, {'query': query.toJson()});
              expect((call.params['query'] as Map)['filters'], [
                {'filter': 'inProgress', 'include': false},
              ]);
              return {
                'ids': [9, 7],
                'items': [book],
                'category': -2,
                'libraryCount': 12,
                'resume': second,
                'tabs': [
                  {'id': -2, 'name': '', 'count': 2},
                ],
              };
            case 'shelf_window':
              expect(call.params, {'query': query.toJson(), 'offset': 1});
              return {
                'total': 2,
                'items': [second],
              };
            case 'shelf_page':
              expect(call.params, {
                'ids': [7, 9],
              });
              return [second, book];
            case 'shelf_random':
              expect(call.params, isEmpty);
              return null;
            case 'shelf_selection_categories':
              expect(call.params, {
                'ids': [9, 7],
              });
              return [
                {'id': 4, 'name': 'Sea', 'memberCount': 1, 'checked': false},
              ];
          }
          throw StateError('Unexpected shelf request');
        }),
      );
      final scope = await api.shelfQuery(db: db, query: query);
      expect(scope.ids, [9, 7]);
      expect(scope.items.single.id, 9);
      expect(scope.items.single.shelf, isNull);
      expect(scope.resume?.id, 7);
      expect(scope.resume?.shelf?.sourceLanguage, 'EN');
      expect(scope.tabs.single.id, -2);
      expect(scope.libraryCount, 12);
      final window = await api.shelfWindow(db: db, query: query, offset: 1);
      expect(window.total, 2);
      expect(window.items.single.id, 7);
      expect(window.items.single.lastRead, 124);
      expect(window.items.single.shelf?.fetchedAt, 44);
      expect(window.items.single.shelf?.lastUpdated, 22.75);
      expect(window.items.single.shelf?.publicationStatus, 2);
      final page = await api.shelfPage(db: db, ids: [7, 9]);
      expect(page.map((b) => b.id), [7, 9]);
      expect(page.first.shelf?.sourceId, 'org.omnira.testsource');
      expect(page.first.shelf?.isLocal, isFalse);
      expect(page.last.shelf, isNull);
      expect(await api.shelfRandom(db: db), isNull);
      final categories = await api.shelfSelectionCategories(
        db: db,
        ids: scope.ids,
      );
      expect(categories.single.memberCount, 1);
    },
  );

  test(
    'reading RPCs keep raw chapters, glossary choices and revisions distinct',
    () async {
      const db = 'private.db';
      const row = wire.TextRule(
        id: 'a',
        kind: wire.RuleKind.filter,
        source: r'^AD',
        target: '',
        enabled: true,
        matchCase: false,
        isRegex: true,
        bookId: 9,
        termType: wire.TermType.custom,
        note: '',
      );
      const server = wire.ReadingServer(
        endpoint: 'https://service.test/translate',
        source: 'auto',
        target: 'fr',
        provider: 'libreTranslate',
        model: '',
        prompt: '',
        tuning: null,
      );
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          switch (call.method) {
            case 'read_prepared_chapter':
              expect(call.params['id'], 9);
              return {
                'title': 'Pier',
                'original': 'AD\nBoat',
                'display': call.params['index'] == 0 ? 'Boat' : null,
              };
            case 'prepare_text':
              expect(call.params, {
                'bookId': 9,
                'text': 'Boat',
                'glossary': true,
              });
              return 'Bateau';
            case 'reading_rules_revision':
              return 7;
            case 'reading_rule_put':
              expect(call.params, {'entry': row.toJson(), 'revision': 7});
            case 'reading_rule_move':
              expect(call.params, {'id': 'a', 'direction': -1, 'revision': 7});
            case 'reading_rule_remove':
              expect(call.params, {'id': 'a', 'revision': 7});
            case 'reading_reset':
              expect(call.params, {'revision': 7});
            case 'reading_server_set':
              expect(call.params['revision'], 7);
              expect(call.params.containsKey('server'), isTrue);
            case 'reading_preferences':
              expect(call.params, isEmpty);
            default:
              fail(call.method);
          }
          return {
            'revision': 8,
            'rules': [row.toJson()],
            'server': call.params['server'],
          };
        }, log: calls),
      );
      final chapter = await api.readPreparedChapter(db: db, id: 9, index: 0);
      expect(chapter.original, 'AD\nBoat');
      expect(chapter.display, 'Boat');
      expect(
        (await api.readPreparedChapter(db: db, id: 9, index: 1)).display,
        isNull,
      );
      expect(
        await api.prepareText(db: db, bookId: 9, text: 'Boat', glossary: true),
        'Bateau',
      );
      final rev = await api.readingRulesRevision(db: db);
      expect(
        (await api.readingPreferences(db: db)).rules.single.kind,
        wire.RuleKind.filter,
      );
      expect(
        (await api.readingRulePut(db: db, entry: row, revision: rev)).revision,
        8,
      );
      await api.readingRuleMove(db: db, id: 'a', direction: -1, revision: rev);
      await api.readingRuleRemove(db: db, id: 'a', revision: rev);
      expect(
        (await api.readingServerSet(
          db: db,
          server: server,
          revision: rev,
        )).server?.target,
        'fr',
      );
      expect(
        (await api.readingServerSet(
          db: db,
          server: null,
          revision: rev,
        )).server,
        isNull,
      );
      await api.readingReset(db: db, revision: rev);
      expect(calls.length, 11);
    },
  );

  test(
    'storage uses explicit scopes and sends no local paths or content',
    () async {
      const db = 'private database';
      const book = {
        'id': 42,
        'title': 'Harbor',
        'author': 'A',
        'chapterCount': 4,
        'unread': 1,
        'downloaded': 3,
        'chapter': 0,
        'progress': 0,
        'hasCover': false,
        'favorite': true,
        'lastRead': 0,
      };
      api.configureHttpApi(
        _client((call) {
          switch (call.method) {
            case 'storage_list':
              expect(call.params, {'cursor': 'next', 'limit': 1});
              return {
                'books': 2,
                'chapters': 5,
                'offline': 4,
                'linked': 1,
                'reclaimable': 1,
                'protectedChapters': 2,
                'items': [
                  {
                    'book': book,
                    'linked': true,
                    'removable': 2,
                    'readRemovable': 1,
                  },
                ],
                'nextCursor': null,
              };
            case 'storage_preview':
              expect(call.params, {'bookId': null, 'onlyReadChapters': true});
              return {
                'bookTitle': null,
                'books': 1,
                'chapters': 1,
                'previewId': 'selection',
              };
            case 'storage_cleanup':
              expect(call.params, {
                'bookId': null,
                'onlyReadChapters': true,
                'previewId': 'selection',
              });
              return 1;
            default:
              fail(call.method);
          }
        }),
      );
      final page = await api.storageList(db: db, cursor: 'next', limit: 1);
      expect(page.items.single.book.id, 42);
      expect(page.items.single.removable, 2);
      expect(page.items.single.readRemovable, 1);
      expect(page.protectedChapters, 2);
      expect(page.nextCursor, isNull);
      final preview = await api.storagePreview(db: db, onlyReadChapters: true);
      expect(preview.bookTitle, isNull);
      expect(preview.chapters, 1);
      expect(
        await api.storageCleanup(
          db: db,
          onlyReadChapters: true,
          previewId: preview.previewId,
        ),
        1,
      );
    },
  );

  test('download polling transfers changes and carries a scoped verification token', () async {
    const db = 'private database';
    final jobs = [
      {
        'bookId': 3,
        'title': 'Sea',
        'total': 2,
        'completed': 1,
        'state': 'failed',
        'failure': 'verification',
      },
    ];
    final response = {
      'jobs': jobs,
      'revision': 44,
      'wakeAfterMs': null,
      'challenge': {
        'bookId': 3,
        'sourceId': 'fixture',
        'request': '',
        'token': 'opaque',
      },
    };
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        expect(call.params.containsKey('dir'), isFalse);
        switch (call.method) {
          case 'downloads_load' || 'downloads_work':
            expect(call.params, isEmpty);
          case 'downloads_repair':
            expect(call.params, {
              'bookId': 3,
              'chapters': [7, 2],
              'tokens': ['first', 'second'],
            });
          case 'downloads_add' || 'downloads_exclude':
            expect(call.params, {
              'bookId': 3,
              'chapters': [7, 2],
            });
          case 'downloads_poll':
            if (call.params['revision'] == 44) return null;
          case 'downloads_control':
            expect(call.params, {'operation': 'retryFailed', 'bookId': null});
          case 'downloads_verify':
            expect(call.params['expected'], response['challenge']);
          default:
            fail(call.method);
        }
        return response;
      }),
    );
    final queue = await api.downloadsLoad(db: db);
    expect(queue.jobs.single.failure, wire.DownloadFailure.verification);
    expect(queue.jobs.single.lastChapterBytesPerSecond, isNull);
    expect(queue.jobs.single.state, wire.DownloadState.failed);
    await api.downloadsAdd(db: db, bookId: 3, chapters: [7, 2]);
    final repair = await api.downloadsRepair(
      db: db,
      bookId: 3,
      chapters: [7, 2],
      tokens: ['first', 'second'],
    );
    expect(repair.revision, 44);
    await api.downloadsExclude(db: db, bookId: 3, chapters: [7, 2]);
    await api.downloadsControl(
      db: db,
      operation: wire.DownloadAction.retryFailed,
    );
    await api.downloadsWork(db: db, dir: 'private');
    expect(await api.downloadsPoll(db: db, revision: 44), isNull);
    final previous = response['jobs'];
    response['jobs'] = [
      {
        ...jobs.single,
        'state': 'queued',
        'failure': null,
        'lastChapterBytesPerSecond': 4096,
      },
    ];
    final polled = await api.downloadsPoll(db: db, revision: 43);
    expect(polled?.revision, 44);
    expect(polled?.jobs.single.lastChapterBytesPerSecond, 4096);
    response['jobs'] = previous;
    await api.downloadsVerify(db: db, expected: queue.challenge!);
  });

  test(
    'redirect reviews send only the ticket and the exact decision',
    () async {
      const dir = 'private-client-directory';
      const ticket = 'fixture-player';
      const declined = 'https://alternate.example.test';
      const origin = 'https://media.example.test:8443';
      final calls = <_Call>[];
      final replies = <Object?>[
        null,
        declined,
        null,
        origin,
        null,
        const _Failure('video.stale'),
        const _Failure('video.expired'),
      ];
      api.configureHttpApi(
        _client((_) => replies[calls.length - 1], log: calls),
      );
      Future<String?> pending() =>
          api.videoRedirectOrigin(dir: dir, ticket: ticket);
      Future<void> decide(String reviewed, bool approved) =>
          api.videoRedirectDecision(
            dir: dir,
            ticket: ticket,
            origin: reviewed,
            approved: approved,
          );

      expect(await pending(), isNull);
      expect(await pending(), declined);
      await decide(declined, false);
      expect(await pending(), origin);
      await decide(origin, true);
      await expectLater(
        decide(origin, true),
        throwsA(
          isA<api.RpcFailure>().having((e) => e.message, 'code', 'video.stale'),
        ),
      );
      await expectLater(
        pending(),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.message,
            'code',
            'video.expired',
          ),
        ),
      );

      const query = 'video_redirect_origin';
      const decision = 'video_redirect_decision';
      expect(calls.map((call) => call.method), [
        query,
        query,
        decision,
        query,
        decision,
        decision,
        query,
      ]);
      const lookup = {'ticket': ticket};
      const allow = {'ticket': ticket, 'origin': origin, 'approved': true};
      expect(calls.map((call) => call.params), [
        lookup,
        lookup,
        {'ticket': ticket, 'origin': declined, 'approved': false},
        lookup,
        allow,
        allow,
        lookup,
      ]);
    },
  );

  test(
    'media adapters send bytes as base64 and never expose local paths',
    () async {
      const db = 'client path';
      final data = Uint8List.fromList([1, 4, 250, 2]);
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          switch (call.method) {
            case 'reader_font_save':
              expect(call.params['data'], base64Encode(data));
              return {'digest': 'a', 'name': 'Lora', 'size': 4};
            case 'reader_font_read':
              return call.params['digest'] == 'a' ? base64Encode(data) : null;
            case 'reader_font_deselect':
              expect(call.params, {'digest': 'a'});
              return null;
            case 'reader_font_collect':
              expect(call.params['keep'], ['a']);
              return null;
            case 'validate_wave':
              expect(call.params, {
                'size': 123456,
                'header': base64Encode(data),
              });
              return null;
            default:
              fail(call.method);
          }
        }),
      );
      final face = await api.readerFontSave(db: db, data: data);
      expect(face.name, 'Lora');
      expect(
        await api.readerFontRead(
          db: db,
          digest: face.digest,
          name: face.name,
          size: face.size,
        ),
        data,
      );
      expect(await api.readerFontRead(db: db, digest: 'missing'), isNull);
      await api.readerFontDeselect(db: db, digest: face.digest);
      await api.readerFontCollect(db: db, keep: ['a']);
      await api.validateWave(header: data, size: 123456);
    },
  );

  test(
    'Drive upload binds the approved revision and never downgrades',
    () async {
      const db = 'local-only.sqlite';
      const file = {'id': 'remote', 'name': 'Winter.nrb'};
      final calls = <_Call>[];
      var supported = true;
      api.configureHttpApi(
        _client((call) {
          return switch (call.method) {
            'drive_upload_checked' when supported => file,
            'drive_upload_checked' => const _Failure(
              "unknown RPC method 'drive_upload_checked'",
            ),
            'drive_upload' => file,
            _ => fail('Unexpected method ${call.method}'),
          };
        }, log: calls),
      );
      final uploaded = await api.driveUploadChecked(
        db: db,
        transfer: 'approved',
        revision: 41,
      );
      expect(uploaded.name, 'Winter.nrb');
      expect(calls.single.method, 'drive_upload_checked');
      expect(calls.single.params, {'transfer': 'approved', 'revision': 41});

      supported = false;
      calls.clear();
      await expectLater(
        api.driveUploadChecked(db: db, transfer: 'second', revision: 42),
        throwsA(
          isA<api.RpcFailure>().having(
            (error) => error.message,
            'code',
            'drive.upgrade',
          ),
        ),
      );
      expect(calls.single.method, 'drive_upload_checked');
      expect(calls.single.params, {'transfer': 'second', 'revision': 42});

      calls.clear();
      expect(
        (await api.driveUpload(db: db, transfer: 'legacy')).name,
        'Winter.nrb',
      );
      expect(calls.single.method, 'drive_upload');
      expect(calls.single.params, {'transfer': 'legacy'});
    },
  );

  test('cloud and Drive RPCs send no database path and decode compact transfer results', () async {
    const local = 'local-only.sqlite';
    final calls = <_Call>[];
    final state = {
      'revision': 41,
      'queue': [
        {
          'id': 'row',
          'kind': 'book',
          'entityId': 'entry',
          'summary': '',
          'updatedAtMs': 1730000000000,
          'attempts': 1,
          'failure': 'network',
          'title': 'Spring',
          'chapter': 0,
          'progress': 0.5,
        },
      ],
      'conflicts': <Object>[],
      'devices': <Object>[],
      'strategy': 'keepLocal',
      'lastSyncedAtMs': 0,
      'drive': {
        'clientId': 'test',
        'accountLabel': 'Device',
        'connected': true,
        'pending': false,
        'hasAccessToken': true,
        'hasRefreshToken': false,
      },
    };
    final report = {
      'added': 2,
      'duplicates': 0,
      'unavailable': 0,
      'quotes': 0,
      'reviews': 0,
      'translations': 0,
      'warnings': [
        {'kind': 'cloudStrategy', 'count': 1},
      ],
    };
    api.configureHttpApi(
      _client((call) {
        expect(call.params, isNot(contains('db')));
        return switch (call.method) {
          'cloud_revision' => 41,
          'drive_begin' => {
            'state': state,
            'url': 'https://accounts.example/authorize',
          },
          'drive_preview' => {'token': 'approval', 'report': report},
          'drive_apply' => report,
          'drive_progress' => {'bytes': 8, 'total': 20},
          'drive_list' => [
            {'id': 'remote', 'name': 'Winter.nrb'},
          ],
          'drive_cancel' || 'drive_discard' => null,
          'cloud_status' ||
          'cloud_load' ||
          'cloud_set_strategy' ||
          'cloud_sync_library' ||
          'cloud_sync_configured_library' ||
          'cloud_sync_configured_queue' ||
          'cloud_resolve' => state,
          _ => fail('Unexpected method ${call.method}'),
        };
      }, log: calls),
    );
    final loaded = await api.cloudLoad(db: local, platform: 'web');
    expect(loaded.queue.single.failure, wire.CloudFailure.network);
    expect(loaded.drive.hasRefreshToken, isFalse);
    expect(
      (await api.cloudStatus(db: local)).queue.single.failure,
      wire.CloudFailure.network,
    );
    expect(calls.last.params, isEmpty);
    expect(await api.cloudRevision(db: local), 41);
    await api.cloudSetStrategy(
      db: local,
      strategy: wire.CloudStrategy.keepLocal,
      revision: 41,
    );
    expect(calls.last.params, {'strategy': 'keepLocal', 'revision': 41});
    await api.cloudSyncLibrary(
      db: local,
      url: 'https://public.example',
      anonKey: 'fixture',
      includeManifest: false,
      revision: 41,
    );
    expect(calls.last.params['includeManifest'], isFalse);
    const url = 'https://reader.example';
    await api.cloudSyncConfiguredQueue(
      db: local,
      revision: 41,
      configRevision: 7,
      approvedUrl: url,
    );
    expect(calls.last.params, {
      'revision': 41,
      'configRevision': 7,
      'approvedUrl': url,
    });
    await api.cloudSyncConfiguredLibrary(
      db: local,
      revision: 41,
      configRevision: 7,
      approvedUrl: url,
      includeManifest: true,
    );
    expect(calls.last.params, {
      'revision': 41,
      'configRevision': 7,
      'approvedUrl': url,
      'includeManifest': true,
    });
    await api.cloudResolve(
      db: local,
      id: 'row',
      choice: wire.CloudChoice.local,
      revision: 41,
    );
    expect(calls.last.params['choice'], 'local');
    final handoff = await api.driveBegin(
      db: local,
      revision: 41,
      reply: 'Return',
    );
    expect(handoff.state.strategy, wire.CloudStrategy.keepLocal);
    expect((await api.driveList(db: local)).single.name, 'Winter.nrb');
    const transfer = 'ticket';
    final plan = await api.drivePreview(
      db: local,
      fileId: 'remote',
      transfer: transfer,
    );
    expect(calls.last.params, {'fileId': 'remote', 'transfer': transfer});
    expect(
      plan.report.warnings.single.kind,
      wire.RestoreNoticeKind.cloudStrategy,
    );
    expect((await api.driveApply(db: local, token: plan.token)).added, 2);
    expect(calls.last.params, {'token': 'approval'});
    expect((await api.driveProgress(db: local, transfer: transfer))?.bytes, 8);
    await api.driveCancel(db: local, transfer: transfer);
    await api.driveDiscard(db: local, token: plan.token);
  });

  test(
    'source comparison sends hashes and keeps the challenge in the server',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('dir'), isFalse);
          final verified = call.params['verified'] == true;
          return switch (call.method) {
            'wasm_compare_start' => 'session',
            'wasm_compare_cancel' => null,
            'wasm_compare_poll' => {
              'done': verified ? 2 : 0,
              'total': 2,
              'finished': verified,
              'entries': [
                if (verified)
                  {
                    'sourceId': 'provider',
                    'bookKey': 'abc',
                    'title': 'Waves',
                    'author': null,
                    'coverUrl': null,
                    'titleScore': 1,
                    'isCurrentSource': true,
                    'chapterCount': 23,
                    'latestChapter': 'Epílogo',
                  },
              ],
              'unavailable': [if (verified) 'missing'],
              'challenge': verified
                  ? null
                  : {'id': 'ticket', 'sourceId': 'provider', 'marker': ''},
            },
            _ => throw StateError(call.method),
          };
        }, log: calls),
      );
      const local = 'private/source/path';
      final selection = wire.ComparisonSource(id: 'provider', sha256: 'f' * 64);
      final token = await api.wasmCompareStart(
        dir: local,
        query: 'Waves',
        sources: [selection],
        currentSourceId: 'provider',
      );
      expect(calls.single.params, {
        'query': 'Waves',
        'sources': [selection.toJson()],
        'currentSourceId': 'provider',
      });
      final pending = await api.wasmComparePoll(dir: local, token: token);
      expect(pending.challenge?.marker, isEmpty);
      final complete = await api.wasmComparePoll(
        dir: local,
        token: token,
        challengeId: pending.challenge!.id,
        verified: true,
      );
      expect(calls.last.params, {
        'token': 'session',
        'challengeId': 'ticket',
        'verified': true,
      });
      expect(complete.entries.single.titleScore, 1.0);
      expect(complete.entries.single.latestChapter, 'Epílogo');
      expect(complete.unavailable, ['missing']);
      await api.wasmCompareCancel(dir: local, token: token);
      expect(calls.last.params, {'token': 'session'});
    },
  );

  test('translation jobs serialize consent, typed issues and separate foreground results', () async {
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        final submitted =
            call.method == 'translation_start' ||
            call.method == 'translation_enqueue_next' ||
            call.method == 'translation_start_exclusive';
        return switch (call.method) {
          'translation_bilingual_columns' => [0, 5, 0, 3],
          'translation_review_next' => {
            'chapterIndex': 3,
            'title': 'Pier',
            'identity': 'identity',
          },
          'translation_bilingual' => 'Ferry\n\nBac',
          'translation_result' =>
            call.params['id'] == 'gone'
                ? const _Failure('translation.stale')
                : 'Bac',
          'translation_start' ||
          'translation_enqueue_next' ||
          'translation_start_exclusive' ||
          'translation_inspect' ||
          'translation_state' ||
          'translation_control' => {
            'submitted': [if (submitted) 't'],
            'paused': false,
            'tasks': [
              {
                'id': 't',
                'bookId': 9,
                'chapterIndex': 3,
                'title': 'Pier',
                'status': submitted ? 'queued' : 'failed',
                'done': 0,
                'total': 1,
                'issue': submitted ? null : 'badResponse',
                'foreground': false,
                'saved': false,
                'useGlossary': true,
                'revision': 15,
              },
            ],
          },
          _ => throw StateError(call.method),
        };
      }, log: calls),
    );
    const db = 'private.db';
    final state = await api.translationStart(
      db: db,
      request: wire.TranslationRequest(
        bookId: 9,
        chapterIndices: Uint32List.fromList([3]),
        useGlossary: true,
        revision: 15,
        approved: true,
        apiKey: '',
      ),
    );
    expect(state.submitted, ['t']);
    expect(state.tasks.single.status, wire.TranslationTaskStatus.queued);
    expect(calls.single.params['request'], {
      'bookId': 9,
      'chapterIndices': [3],
      'text': null,
      'useGlossary': true,
      'revision': 15,
      'approved': true,
      'apiKey': '',
    });
    final inspection = await api.translationInspect(
      db: db,
      bookId: 9,
      chapterIndex: 3,
      replaceExisting: false,
    );
    expect(inspection.submitted, isEmpty);
    expect(calls.last.method, 'translation_inspect');
    expect(calls.last.params, {
      'bookId': 9,
      'chapterIndex': 3,
      'replaceExisting': false,
    });
    final request = wire.TranslationRequest(
      bookId: 9,
      chapterIndices: Uint32List.fromList([3]),
      useGlossary: true,
      revision: 15,
      approved: true,
      apiKey: '',
    );
    final exclusive = await api.translationStartExclusive(
      db: db,
      request: request,
      replaceExisting: true,
    );
    expect(exclusive.submitted, ['t']);
    final beforeSecret = calls.length;
    const secret = 'synthetic-private';
    final withKey = wire.TranslationRequest(
      bookId: 9,
      chapterIndices: Uint32List.fromList([3]),
      useGlossary: false,
      revision: 15,
      approved: true,
      apiKey: secret,
    );
    final refused = throwsA(
      isA<api.RpcFailure>().having(
        (error) => error.message,
        'privacy refusal',
        'translation.rejected',
      ),
    );
    await expectLater(
      api.translationStartExclusive(
        db: db,
        request: withKey,
        replaceExisting: false,
      ),
      refused,
    );
    await expectLater(api.translationStart(db: db, request: withKey), refused);
    await expectLater(
      api.translationControl(
        db: db,
        action: wire.TranslationAction.retry,
        id: 't',
        apiKey: secret,
      ),
      refused,
    );
    await expectLater(
      api.translationEnqueueNext(
        db: db,
        request: withKey,
        foregroundJob: 't',
        identity: 'identity',
      ),
      refused,
    );
    await expectLater(
      api.translationModels(
        db: db,
        provider: 'openAi',
        endpoint: '',
        apiKey: secret,
      ),
      refused,
    );
    await expectLater(
      api.translationCatalogApprove(
        db: db,
        revision: 15,
        titles: true,
        descriptions: false,
        apiKey: secret,
      ),
      refused,
    );
    expect(calls.length, beforeSecret);
    expect(calls.last.method, 'translation_start_exclusive');
    expect(calls.last.params, {
      'request': request.toJson(),
      'replaceExisting': true,
    });
    expect(
      (await api.translationState(db: db)).tasks.single.issue,
      wire.TranslationIssue.badResponse,
    );
    expect(calls.last.params, isEmpty);
    await api.translationControl(
      db: db,
      action: wire.TranslationAction.retry,
      id: 't',
      apiKey: '',
    );
    expect(calls.last.params, {'action': 'retry', 'id': 't', 'apiKey': ''});
    expect(await api.translationResult(db: db, id: 't'), 'Bac');
    await expectLater(
      api.translationResult(db: db, id: 'gone'),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.message,
          'code',
          'translation.stale',
        ),
      ),
    );
    expect(
      await api.translationBilingual(original: 'Ferry', translated: 'Bac'),
      'Ferry\n\nBac',
    );
    expect(
      await api.translationBilingualColumns(
        original: 'Ferry',
        translated: 'Bac',
      ),
      [0, 5, 0, 3],
    );
    final reviewed = await api.translationReviewNext(
      db: db,
      bookId: 9,
      chapterIndex: 2,
      revision: 15,
    );
    expect(reviewed!.chapterIndex, 3);
    expect(calls.last.params, {'bookId': 9, 'chapterIndex': 2, 'revision': 15});
    final next = await api.translationEnqueueNext(
      db: db,
      request: request,
      foregroundJob: 't',
      identity: reviewed.identity,
    );
    expect(next.submitted, ['t']);
    expect(calls.last.params, {
      'request': request.toJson(),
      'foregroundJob': 't',
      'identity': 'identity',
    });
  });

  test('speech web adapter carries only selected passages, profiling and revisions', () async {
    const server = wire.SpeechServer(
      kind: wire.SpeechProvider.piper,
      address: 'http://127.0.0.1:5000/',
      speaker: '',
      language: '',
      model: '',
      speed: 1,
      apiName: '',
      parameters: '["{text}"]',
      outputIndex: 0,
      legacy: false,
    );
    const voice = wire.SpeechProfile(
      id: 'voice',
      name: 'Piper',
      server: server,
    );
    const db = 'device-only';
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('dbPath'), isFalse);
        expect(call.params.containsKey('db'), isFalse);
        switch (call.method) {
          case 'speech_validate':
            return call.params['server'];
          case 'speech_legacy_matches':
            expect(call.params, {
              'bookId': 7,
              'index': 2,
              'title': 'Lake · Same',
            });
            return 2;
          case 'speech_passage_ends':
            return [319, 321];
          case 'speech_render':
          case 'speech_probe':
            expect(call.params, {
              'passage': 'One passage',
              'requestId': call.method,
              'approved': true,
              'server': server.toJson(),
            });
            if (call.method == 'speech_render') {
              return base64Encode([0, 127, 255]);
            }
            return {
              'sampleRate': 16000,
              'channels': 1,
              'bitsPerSample': 16,
              'durationSeconds': 0.1,
              'bytes': 3244,
            };
          case 'speech_cancel':
            expect(call.params, {'requestId': 'stop-me'});
            return null;
          case 'speech_profile_save':
            expect(call.params, {
              'profile': voice.toJson(),
              'expectedRevision': 7,
            });
            break;
          case 'speech_profile_select':
            expect(call.params, {'id': null, 'expectedRevision': 7});
            break;
          case 'speech_profile_delete':
            expect(call.params, {'id': 'voice', 'expectedRevision': 7});
            break;
          case 'speech_profiles_load':
            expect(call.params, isEmpty);
            break;
          default:
            fail('Unexpected ${call.method}');
        }
        return {
          'items': [voice.toJson()],
          'revision': 7,
          'activeId': 'voice',
        };
      }, log: calls),
    );
    expect((await api.speechValidate(server: server)).kind, server.kind);
    expect(await api.speechPassageEnds(text: '${'a' * 319}😀'), [319, 321]);
    expect(
      await api.speechLegacyMatches(
        db: db,
        bookId: 7,
        index: 2,
        title: 'Lake · Same',
      ),
      2,
    );
    final saved = await api.speechProfilesLoad(dbPath: db);
    expect(saved.items.single.server.address, server.address);
    expect(saved.activeId, voice.id);
    await api.speechProfileSave(
      dbPath: db,
      profile: voice,
      expectedRevision: saved.revision,
    );
    await api.speechProfileSelect(
      dbPath: db,
      id: null,
      expectedRevision: saved.revision,
    );
    await api.speechProfileDelete(
      dbPath: db,
      id: voice.id,
      expectedRevision: saved.revision,
    );
    final metadata = await api.speechProbe(
      server: server,
      passage: 'One passage',
      approved: true,
      requestId: 'speech_probe',
    );
    expect(metadata.durationSeconds, 0.1);
    expect(
      await api.speechRender(
        server: server,
        passage: 'One passage',
        approved: true,
        requestId: 'speech_render',
      ),
      [0, 127, 255],
    );
    await api.speechCancel(requestId: 'stop-me');
    expect(calls, hasLength(10));
  });

  test(
    'sync web projects and report enums preserve the Rust library spelling',
    () async {
      const db = 'local-only';
      const project = {
        'project': 'library',
        'url': 'https://reader.supabase.co',
        'anonKey': 'synthetic',
      };
      const state = {
        'revision': 2,
        'singleUrl': '',
        'hasSingleKey': false,
        'hasOverrides': true,
        'configured': true,
        'requiresReview': false,
        'libraryUrl': 'https://reader.supabase.co',
        'autoBackupEnabled': false,
        'backupIntervalHours': 24,
        'maxLocalBackups': 4,
        'includeCovers': true,
        'wifiSyncEnabled': false,
        'wifiSyncPort': 19199,
      };
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.params.containsKey('db'), isFalse);
          if (call.method == 'sync_config_load') {
            expect(call.params['defaults'], {
              'projects': [project],
              'communityProxyUrl': null,
              'pluginRepoUrl': null,
            });
            return state;
          }
          expect(call.params['revision'], 2);
          if (call.method == 'sync_config_export') return 'fixture';
          return state;
        }, log: calls),
      );
      final initial = await api.syncConfigLoad(
        db: db,
        defaults: wire.SyncDefaults(
          projects: [wire.SyncProjectInput.fromJson(project)],
        ),
      );
      expect(initial.wifiSyncPort, 19199);
      await api.syncConfigProject(
        db: db,
        revision: 2,
        url: 'https://reader.supabase.co',
      );
      await api.syncConfigUpdate(
        db: db,
        revision: 2,
        patch: const wire.SyncSettingsPatch(maxLocalBackups: 4),
      );
      final input = wire.SyncProjectInput.fromJson(project);
      expect(input.project, wire.SyncProject.library_);
      expect(input.toJson(), project);
      final document = await api.syncConfigExport(db: db, revision: 2);
      await api.syncConfigClear(db: db, revision: 2);
      await api.syncConfigImport(db: db, revision: 2, text: document);
      expect(calls.last.params['text'], 'fixture');
      const report = {
        'operation': 'library',
        'pushed': 3,
        'pulled': 0,
        'failed': 0,
      };
      final result = wire.CloudReport.fromJson(report);
      expect(result.operation, wire.CloudOperation.library_);
      expect(result.toJson(), report);
    },
  );

  test('web tracker operations use provider names and revisions without a vault API', () async {
    const db = 'local-only';
    const tracker = wire.Tracker.myAnimeList;
    const title = {'id': '42', 'title': 'Example', 'chapters': 12};
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        return switch (call.method) {
          'tracking_origin' => 'https://example.org',
          'tracking_accounts' => [
            {
              'tracker': 'myAnimeList',
              'connected': true,
              'name': 'Reader',
              'count': 1,
              'revision': 'saved',
              'unreadable': false,
              'rereading': true,
              'scores': true,
              'link': {
                'title': title,
                'automatic': true,
                'last': {'chapter': 3, 'status': 'reading'},
              },
            },
          ],
          'tracking_authorize' => {
            'url': 'https://example.org/authorize',
            'attemptId': 'one',
          },
          'tracking_search' => [title],
          'tracking_connect' ||
          'tracking_change' ||
          'tracking_finish' ||
          'tracking_cancel' ||
          'tracking_record' => null,
          _ => fail('Only typed tracker calls are allowed'),
        };
      }, log: calls),
    );
    final rows = await api.trackingAccounts(db: db, bookId: 8);
    expect(rows.single.link!.last!.status, wire.ReadingStatus.reading);
    final origin = await api.trackingOrigin(address: 'https://example.org/');
    expect(origin, 'https://example.org');
    final attempt = await api.trackingAuthorize(
      db: db,
      tracker: tracker,
      clientId: '1234',
      reply: 'OK',
    );
    await api.trackingFinish(db: db, attemptId: attempt.attemptId!);
    await api.trackingCancel(db: db, attemptId: attempt.attemptId!);
    await api.trackingConnect(
      db: db,
      input: const wire.TrackingSignIn(
        tracker: tracker,
        method: wire.TrackingMethod.token,
        secret: 'one-use',
        clientId: '',
        username: '',
        code: '',
      ),
    );
    final titles = await api.trackingSearch(
      db: db,
      tracker: tracker,
      revision: rows.single.revision,
      query: 'Example',
    );
    expect(calls.last.params, {
      'tracker': 'myAnimeList',
      'revision': 'saved',
      'query': 'Example',
    });
    await api.trackingChange(
      db: db,
      change: wire.TrackingChange(
        tracker: tracker,
        revision: 'saved',
        action: wire.TrackingAction.link,
        bookId: 8,
        title: titles.single,
      ),
    );
    expect((calls.last.params['change'] as Map)['title'], title);
    expect(
      (calls.last.params['change'] as Map).containsKey('reviewKey'),
      isFalse,
    );
    final key = 'a' * 64;
    await api.trackingChange(
      db: db,
      change: wire.TrackingChange(
        tracker: tracker,
        revision: 'saved',
        action: wire.TrackingAction.automatic,
        bookId: 8,
        enabled: true,
        reviewKey: key,
      ),
    );
    expect((calls.last.params['change'] as Map)['reviewKey'], key);
    await api.trackingRecord(
      db: db,
      bookId: 8,
      chapter: 4,
      total: 12,
      incognito: false,
    );
    expect(
      calls
          .where((call) => call.params.toString().contains('one-use'))
          .single
          .method,
      'tracking_connect',
    );
  });

  test('older HTTP responses default only missing additive fields', () async {
    const book = {
      'id': 42,
      'title': 'Across the water',
      'author': 'N.',
      'chapterCount': 3,
      'unread': 1,
      'downloaded': 3,
      'chapter': 1,
      'progress': .5,
      'hasCover': true,
      'favorite': true,
      'lastRead': 3,
      'shelf': null,
    };
    final summary = wire.BookSummary.fromJson(book);
    expect(summary.favorite, isTrue);
    expect(summary.pinned, isFalse);
    expect(summary.archived, isFalse);
    for (final invalid in [null, 1, 'true']) {
      expect(
        () => wire.BookSummary.fromJson({...book, 'pinned': invalid}),
        throwsA(isA<TypeError>()),
      );
    }
    final provider = wire.ArtModel.fromJson({
      'provider': 'offline',
      'address': '',
      'id': 'manual',
      'label': 'Manual',
      'requiresKey': true,
    });
    expect(provider.discoverable, isFalse);
    expect(provider.requiresKey, isTrue);
    final chapter = wire.CommunityChapter.fromJson({
      'mature': false,
      'unclassified': true,
      'revision': 7,
      'endpoint': '',
      'identity': 'book-42',
      'title': 'Across the water',
      'author': 'N.',
      'chapter': 'Dawn',
      'saved': null,
    });
    expect(chapter.unclassified, isTrue);
    expect(chapter.identity, 'book-42');
    expect(chapter.sourceIdentity, isEmpty);
    expect(chapter.savedEngine, isEmpty);
    expect(chapter.savedJob, isEmpty);

    api.configureHttpApi(
      _client(
        (call) => switch (call.method) {
          'reading_preferences' => {
            'revision': 4,
            'server': null,
            'rules': <Object>[],
          },
          'community_reading_leaderboard' => [
            {
              'userId': 'reader-7',
              'username': 'reader',
              'totalReadingTimeMinutes': 321,
              'totalChaptersRead': 8,
              'booksCompleted': 2,
              'readingStreak': 3,
              'rank': 9,
              'hasBadge': false,
              'badgeType': '',
              'isCurrentUser': true,
            },
          ],
          _ => fail('Unexpected method ${call.method}'),
        },
      ),
    );
    final preferences = await api.readingPreferences(db: 'unused');
    expect(preferences.savedModels, isEmpty);
    expect(preferences.revision, 4);
    final rows = await api.communityReadingLeaderboard(
      db: 'unused',
      limit: 1,
      offset: 0,
    );
    final entry = rows.single;
    expect(entry.rank, 9);
    expect(entry.totalReadingTimeMinutes, 321);
    expect(entry.level, 1);
    expect(entry.levelTitle, isEmpty);
    expect(entry.xp, 0);
    expect(entry.xpToNextLevel, 0);
    expect(entry.tier, isEmpty);
  });

  test('community actions send the reviewed destination once and never retry an old method', () async {
    const db = 'ignored local path';
    const target = 'https://account.example.test';
    const login = wire.CommunityLogin(
      email: 'reader@example.test',
      password: 'synthetic-pass',
      username: 'Reader',
    );
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        return const _Failure('community.stale');
      }, log: calls),
    );
    final stale = throwsA(predicate((e) => e.toString() == 'community.stale'));
    for (final signup in [false, true]) {
      await expectLater(
        api.communityLoginAt(
          db: db,
          input: login,
          signup: signup,
          revision: 9,
          approvedUrl: target,
        ),
        stale,
      );
      expect(calls.last.params, {
        'input': login.toJson(),
        'signup': signup,
        'revision': 9,
        'approvedUrl': target,
      });
    }
    await expectLater(
      api.communityResetPasswordAt(
        db: db,
        email: login.email,
        revision: 9,
        approvedUrl: target,
      ),
      stale,
    );
    expect(calls.last.params, {
      'email': login.email,
      'revision': 9,
      'approvedUrl': target,
    });
    await expectLater(
      api.communityClaimCheckIn(db: db, approval: 'example-review'),
      stale,
    );
    expect(calls.last.params, {'approval': 'example-review'});
    for (final speed in [false, true]) {
      final approval = speed ? 'totals-and-speed' : 'totals-only';
      await expectLater(
        api.communitySyncReviewedReadingStats(
          db: db,
          today: 20000,
          approved: true,
          speedApproved: speed,
          approval: approval,
        ),
        stale,
      );
      expect(calls.last.params, {
        'today': 20000,
        'approved': true,
        'speedApproved': speed,
        'approval': approval,
      });
    }
    await expectLater(
      api.communityEvaluateReviewedAchievements(
        db: db,
        approval: 'achievements-only',
      ),
      stale,
    );
    expect(calls.last.params, {'approval': 'achievements-only'});
    expect(calls.map((call) => call.method), [
      'community_login_at',
      'community_login_at',
      'community_reset_password_at',
      'community_claim_check_in',
      'community_sync_reviewed_reading_stats',
      'community_sync_reviewed_reading_stats',
      'community_evaluate_reviewed_achievements',
    ]);
  });

  test('web community sends scoped commands and receives profiles without credentials', () async {
    const db = 'native-path';
    const profile = {
      'id': 'reader-7',
      'email': 'reader@example.test',
      'username': 'reader',
      'displayName': 'Núria',
      'bio': '',
      'avatarUrl': '',
      'coverUrl': '',
      'ethWalletAddress': '',
      'level': 4,
      'xp': 200,
      'levelTitle': '',
      'spiritStones': 5,
      'checkinStreak': 2,
      'lastCheckinDate': '',
      'isSupporter': false,
      'isAdmin': false,
      'badges': <Object>[],
      'createdAt': '',
      'effectiveName': 'Núria',
      'hasDeveloperAccess': false,
    };
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        expect(call.params.containsKey('token'), isFalse);
        return switch (call.method) {
          'community_sign_in' || 'community_update_profile' => profile,
          'community_profile' || 'community_sign_out' => null,
          'community_books' => [],
          'community_sync_reading_glossary' => 14,
          'community_artwork' => base64Encode([1, 2, 3]),
          'community_sync_reading_stats' => const _Failure('community.consent'),
          _ => fail('Unsupported method ${call.method}'),
        };
      }, log: calls),
    );
    const login = wire.CommunityLogin(
      email: 'reader@example.test',
      password: 'synthetic-pass',
      username: '',
    );
    final signed = await api.communitySignIn(db: db, input: login);
    expect(signed.effectiveName, 'Núria');
    // Older servers omit titles until their community schema is upgraded.
    expect(signed.toJson(), {
      ...profile,
      'activeTitleId': '',
      'activeTitleName': '',
    });
    expect(calls.single.params, {'input': login.toJson()});
    await api.communityUpdateProfile(
      db: db,
      input: const wire.CommunityProfilePatch(bio: ''),
    );
    expect(calls.last.params, {
      'input': {'bio': ''},
    });
    await api.communityUpdateProfile(
      db: db,
      input: const wire.CommunityProfilePatch(
        expectedProfileId: 'reader-7',
        avatarUrl: '',
      ),
    );
    expect(calls.last.params, {
      'input': {'expectedProfileId': 'reader-7', 'avatarUrl': ''},
    });
    expect(await api.communityBooks(db: db, limit: 12), isEmpty);
    expect(calls.last.params, {'query': null, 'limit': 12});
    expect(await api.communityArtwork(db: db, artId: 'winter'), [1, 2, 3]);
    expect(calls.last.params, {'artId': 'winter'});
    expect(
      await api.communitySyncReadingGlossary(
        db: db,
        revision: 8,
        configRevision: 4,
        approvedUrl: 'https://demo.example',
      ),
      14,
    );
    expect(calls.last.params, {
      'revision': 8,
      'configRevision': 4,
      'approvedUrl': 'https://demo.example',
    });
    await expectLater(
      api.communitySyncReadingStats(db: db, today: 20260705, approved: false),
      throwsA(predicate((e) => e.toString() == 'community.consent')),
    );
    await api.communitySignOut(db: db);
    expect(calls.last.params, isEmpty);
    expect(await api.communityProfile(db: db, forceRefresh: true), isNull);
    expect(calls.last.params, {'forceRefresh': true});
  });

  test('web diagnostics and cover previews use server-owned paths and bounded views', () async {
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.params.containsKey('db'), isFalse);
        expect(call.params.containsKey('dir'), isFalse);
        return switch (call.method) {
          'runtime_diagnostics' => {
            'databaseBytes': 4096,
            'walBytes': 0,
            'queuedDownloads': 3,
            'pausedDownloads': 1,
            'failedDownloads': 2,
            'queuedChapters': 25,
            'pausedChapters': 4,
            'failedChapters': 1,
            'queuedTranslations': 6,
            'runningTranslations': 2,
            'completedTranslations': 4,
            'failedTranslations': 1,
            'cancelledTranslations': 0,
            'translationsPaused': true,
            'sourceCacheFiles': 2,
            'sourceCacheBytes': 1822,
            'sourceCacheTruncated': true,
          },
          'library_diagnostics' => {
            'schemaVersion': 24,
            'status': 'healthy',
            'counts': {
              'books': 7,
              'linkedBooks': 1,
              'chapters': 200,
              'downloadedChapters': 80,
              'unreadChapters': 49,
              'categories': 2,
              'queuedDownloads': 3,
            },
          },
          'source_diagnostics' => {
            'id': 'fixture',
            'version': 2,
            'language': 'en',
            'enabled': true,
            'sha256': 'abc',
            'baseOrigin': 'https://example.test',
            'localInstall': true,
            'approvedOrigins': ['https://example.test'],
            'coverOrigins': <String>[],
          },
          'wasm_source_cover_preview' =>
            call.params['expectedSha256'] == 'old'
                ? null
                : base64Encode([137, 80, 78, 71]),
          _ => fail('Unsupported method ${call.method}'),
        };
      }, log: calls),
    );
    final snapshot = await api.libraryDiagnostics(
      db: 'ignored',
      checkIntegrity: true,
    );
    expect(snapshot.status, wire.LibraryHealth.healthy);
    expect(snapshot.counts?.queuedDownloads, 3);
    expect(calls.single.params, {'checkIntegrity': true});
    final runtime = await api.runtimeDiagnostics(db: 'ignored');
    expect(runtime.queuedChapters, 25);
    expect(runtime.translationsPaused, isTrue);
    expect(runtime.sourceCacheTruncated, isTrue);
    expect(runtime.sourceCacheBytes, 1822);
    expect(calls.last.params, isEmpty);
    final source = await api.sourceDiagnostics(
      dir: 'ignored',
      sourceId: 'fixture',
    );
    expect(source.approvedOrigins.single, 'https://example.test');
    expect(source.repositoryOrigin, isNull);
    expect(calls.last.params, {'sourceId': 'fixture'});
    Future<Uint8List?> preview(String hash) => api.wasmSourceCoverPreview(
      db: 'ignored',
      dir: 'ignored',
      sourceId: 'fixture',
      expectedSha256: hash,
      url: 'https://example.test/image',
    );
    expect(await preview('old'), isNull);
    expect(await preview('current'), [137, 80, 78, 71]);
    expect(calls.last.params, {
      'sourceId': 'fixture',
      'expectedSha256': 'current',
      'url': 'https://example.test/image',
    });
  });

  test(
    'page actions are bound to an opaque receipt with no local paths or markup',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client(
          (call) => switch (call.method) {
            'wasm_book_page_open' => {
              'sessionId': 's',
              'pageId': 'p',
              'origin': 'https://fixture.example.test',
              'actions': ['book_details', 'chapters'],
              'display': <int>[],
              'paragraphs': ['Book & ink', 'عنوان'],
            },
            'wasm_book_page_prepare' => {
              'receipt': 'r',
              'title': 'Book & ink',
              'publicationStatus': 2,
              'author': 'Writer',
              'chapterCount': 0,
            },
            _ => null,
          },
          log: calls,
        ),
      );
      const url = 'https://fixture.example.test/book/1';
      final document = await api.wasmBookPageOpen(
        db: 'local',
        dir: 'local',
        bookId: 42,
        revision: 7,
        sourceId: 'fixture',
        bookUrl: url,
        plain: true,
      );
      expect(document.display, isEmpty);
      expect(document.paragraphs, ['Book & ink', 'عنوان']);
      expect(calls.single.params, {
        'bookId': 42,
        'revision': 7,
        'sourceId': 'fixture',
        'bookUrl': url,
        'plain': true,
      });
      final review = await api.wasmBookPagePrepare(
        db: 'local',
        dir: 'local',
        sessionId: document.sessionId,
        pageId: document.pageId,
        action: document.actions.first,
      );
      expect(review.title, 'Book & ink');
      expect(review.publicationStatus, 2);
      final selector = {
        'sessionId': 's',
        'pageId': 'p',
        'action': 'book_details',
      };
      expect(calls.last.params, selector);
      await api.wasmBookPageApply(
        db: 'local',
        dir: 'local',
        sessionId: 's',
        pageId: 'p',
        action: 'book_details',
        receipt: review.receipt,
      );
      expect(calls.last.params, {...selector, 'receipt': 'r'});
      await api.wasmBookPageDiscard(
        db: 'local',
        dir: 'local',
        sessionId: 's',
        receipt: 'r',
      );
      expect(calls.last.params, {'sessionId': 's', 'receipt': 'r'});
      await api.wasmBookPageClose(db: 'local', dir: 'local', sessionId: 's');
      expect(calls.last.params, {'sessionId': 's'});
      expect(calls.map((call) => call.method), [
        'wasm_book_page_open',
        'wasm_book_page_prepare',
        'wasm_book_page_apply',
        'wasm_book_page_discard',
        'wasm_book_page_close',
      ]);
    },
  );

  test(
    'repository and installed icons bind the row and omit the local directory',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          return switch (call.method) {
            'wasm_fetch_repository_index_for_preview' => {
              'name': 'Books',
              'repoVersion': 1,
              'sources': <Object>[],
            },
            'wasm_repository_icon' => base64Encode([137, 80, 78, 71]),
            'wasm_source_icon' => null,
            _ => fail('Unexpected method ${call.method}'),
          };
        }, log: calls),
      );
      const repo = 'https://repo.example.test/index.json';
      const url = 'https://repo.example.test/book.png';
      final index = await api.wasmFetchRepositoryIndexForPreview(
        dir: 'ignored',
        url: repo,
      );
      expect(index.name, 'Books');
      expect(calls.single.params, {'url': repo});
      expect(
        await api.wasmRepositoryIcon(
          dir: 'ignored',
          repositoryUrl: repo,
          sourceId: 'fixture',
          moduleSha256: 'digest',
          iconUrl: url,
        ),
        [137, 80, 78, 71],
      );
      expect(calls.last.params, {
        'repositoryUrl': repo,
        'sourceId': 'fixture',
        'moduleSha256': 'digest',
        'iconUrl': url,
      });
      expect(
        await api.wasmSourceIcon(
          dir: 'ignored',
          sourceId: 'fixture',
          moduleSha256: 'digest',
        ),
        isNull,
      );
      expect(calls.last.params, {
        'sourceId': 'fixture',
        'moduleSha256': 'digest',
      });
    },
  );

  test('repository installs bind the selected ID and module hash without a local path', () async {
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) => const _Failure('source.id_mismatch'), log: calls),
    );
    final digest = '2' * 64;
    final entry = wire.WasmRepoEntry(
      id: 'fixture.novel',
      name: 'Fixture',
      lang: 'en',
      version: 3,
      abi: 1,
      nsfw: false,
      origins: const ['https://books.example.test'],
      coverOrigins: const ['https://images.example.test'],
      wasmUrl: 'https://repo.example.test/module.wasm',
      sha256: digest,
      supportedTypes: const ['novel', 'movie'],
      iconUrl: null,
      description: '',
    );
    await expectLater(
      api.wasmInstallFromUrlForSource(
        dir: 'local-only',
        entry: entry,
        repositoryUrl: 'https://repo.example.test/index.json',
      ),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.toString(),
          'code',
          'source.id_mismatch',
        ),
      ),
    );
    expect(calls.single.method, 'wasm_install_from_url_for_source');
    expect(calls.single.params, {
      'entry': {
        'id': 'fixture.novel',
        'name': 'Fixture',
        'lang': 'en',
        'version': 3,
        'abi': 1,
        'nsfw': false,
        'wasmUrl': 'https://repo.example.test/module.wasm',
        'sha256': digest,
        'origins': ['https://books.example.test'],
        'coverOrigins': ['https://images.example.test'],
        'supportedTypes': ['novel', 'movie'],
        'iconUrl': null,
        'description': '',
      },
      'repositoryUrl': 'https://repo.example.test/index.json',
    });
  });

  test(
    'shelf downloads send only ordered IDs and receive one queue projection',
    () async {
      final calls = <_Call>[];
      api.configureHttpApi(
        _client((call) {
          expect(call.method, 'downloads_add_books');
          if ((call.params['bookIds'] as List<Object?>).isEmpty) {
            return const _Failure('downloads.invalid');
          }
          return {
            'queue': {
              'revision': 203,
              'wakeAfterMs': 350,
              'challenge': null,
              'jobs': [
                {
                  'bookId': 9,
                  'title': 'Novel',
                  'completed': 0,
                  'total': 5,
                  'state': 'queued',
                  'failure': null,
                },
              ],
            },
            'selected': 5,
            'failed': 1,
          };
        }, log: calls),
      );
      final result = await api.downloadsAddBooks(
        db: 'private-directory',
        bookIds: [9, 7, 10],
        unreadOnly: true,
      );
      expect(calls.single.params, {
        'bookIds': [9, 7, 10],
        'unreadOnly': true,
      });
      expect(result.selected, 5);
      expect(result.failed, 1);
      expect(result.queue.revision, 203);
      expect(result.queue.jobs.single.bookId, 9);
      expect(result.queue.wakeAfterMs, 350);
      await expectLater(
        api.downloadsAddBooks(
          db: 'private-directory',
          bookIds: [],
          unreadOnly: false,
        ),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.toString(),
            'code',
            'downloads.invalid',
          ),
        ),
      );
    },
  );

  test('chapter pages preserve stable ordinals and UTF-8 cursors', () async {
    const db = 'local-only';
    const query = wire.ChapterQuery(
      bookId: 7,
      order: wire.ChapterOrder.title,
      descending: true,
      search: '灯',
      filters: [
        wire.ChapterConstraint(
          filter: wire.ChapterFilter.locked,
          include: false,
        ),
      ],
      offset: 2,
      limit: 1,
    );
    api.configureHttpApi(
      _client((call) {
        switch (call.method) {
          case 'chapter_page':
            expect(call.params, {
              'query': {
                'bookId': 7,
                'order': 'title',
                'descending': true,
                'search': '灯',
                'filters': [
                  {'filter': 'locked', 'include': false},
                ],
                'offset': 2,
                'limit': 1,
              },
            });
            return {
              'total': 4,
              'items': [
                {
                  'bookId': 7,
                  'index': 19,
                  'title': '灯',
                  'bookmarked': true,
                  'wasRead': false,
                  'available': true,
                },
              ],
            };
          case 'chapter_text':
            final offset = call.params['offset'] as int;
            expect(call.params, {
              'bookId': 7,
              'index': 19,
              'offset': offset,
              'limit': 4,
            });
            if (offset != 0 && offset != 4) {
              return const _Failure('collection.invalid');
            }
            return {
              'bookId': 7,
              'index': 19,
              'offset': offset,
              'nextOffset': offset == 0 ? 4 : null,
              'totalBytes': 8,
              'text': offset == 0 ? '灯a' : '🌙',
            };
        }
        throw StateError('Unexpected chapter request');
      }),
    );
    final page = await api.chapterPage(db: db, query: query);
    final entry = page.items.single;
    expect(page.total, 4);
    expect(entry.index, 19);
    expect(entry.title, '灯');
    expect(entry.bookmarked, isTrue);
    expect(entry.wasRead, isFalse);
    expect(entry.available, isTrue);
    Future<wire.ChapterText> read(int offset) => api.chapterText(
      db: db,
      bookId: entry.bookId,
      index: entry.index,
      offset: offset,
      limit: 4,
    );
    final first = await read(0);
    expect(first.nextOffset, 4);
    expect(first.totalBytes, 8);
    final last = await read(first.nextOffset!);
    expect(last.offset, first.nextOffset);
    expect(last.nextOffset, isNull);
    expect(first.text + last.text, '灯a🌙');
    await expectLater(
      read(1),
      throwsA(
        isA<api.RpcFailure>().having(
          (e) => e.message,
          'code',
          'collection.invalid',
        ),
      ),
    );
  });

  test('global bookmarks and annotations omit unrequested content', () async {
    const db = 'local-only';
    const query = wire.ChapterQuery(
      order: wire.ChapterOrder.source,
      descending: false,
      filters: [
        wire.ChapterConstraint(
          filter: wire.ChapterFilter.bookmarked,
          include: true,
        ),
      ],
      offset: 10,
      limit: 5,
    );
    api.configureHttpApi(
      _client((call) {
        if (call.method == 'chapter_page') {
          expect(call.params, {
            'query': {
              'bookId': null,
              'order': 'source',
              'descending': false,
              'search': null,
              'filters': [
                {'filter': 'bookmarked', 'include': true},
              ],
              'offset': 10,
              'limit': 5,
            },
          });
          return {'total': 10, 'items': <Object>[]};
        }
        expect(call.method, 'annotation_page');
        final scoped = call.params['includeText'] == true;
        expect(call.params, {
          'bookId': scoped ? 4 : null,
          'index': scoped ? 0 : null,
          'includeText': scoped,
          'offset': 0,
          'limit': 2,
        });
        return [
          {
            'id': 14,
            'bookId': 4,
            'index': 0,
            'revision': 7,
            'color': 0xff336699,
            'updatedAt': 123.5,
            'hasNote': true,
            if (scoped) 'quote': 'Moon',
            if (scoped) 'note': 'Luna',
          },
        ];
      }),
    );
    final end = await api.chapterPage(db: db, query: query);
    expect(end.total, 10);
    expect(end.items, isEmpty);
    final metadata = (await api.annotationPage(
      db: db,
      includeText: false,
      offset: 0,
      limit: 2,
    )).single;
    expect(metadata.hasNote, isTrue);
    expect(metadata.note, isNull);
    expect(metadata.quote, isNull);
    expect(metadata.color, 0xff336699);
    expect(metadata.updatedAt, 123.5);
    final full = (await api.annotationPage(
      db: db,
      bookId: metadata.bookId,
      index: metadata.index,
      includeText: true,
      offset: 0,
      limit: 2,
    )).single;
    expect(full.id, metadata.id);
    expect(full.revision, 7);
    expect(full.note, 'Luna');
    expect(full.quote, 'Moon');
  });

  test(
    'overlapping refreshes use transaction counts and reject stale identities',
    () async {
      const db = 'local-only';
      const details = wire.LinkedDetails(
        sourceId: 'fixture',
        bookUrl: 'https://example.test/8',
        title: 'Harbor',
        author: 'River',
        synopsis: '',
        chapters: [
          wire.LinkedChapter(title: 'New', url: 'https://example.test/8/3'),
        ],
      );
      var appended = false;
      api.configureHttpApi(
        _client((call) {
          switch (call.method) {
            case 'refresh_targets':
              expect(call.params, {
                'bookIds': [8, 6, 3],
              });
              return [
                for (final id in [8, 3])
                  {
                    'bookId': id,
                    'revision': 4,
                    'sourceId': details.sourceId,
                    'bookUrl': 'https://example.test/$id',
                    'title': details.title,
                    'author': details.author,
                  },
              ];
            case 'refresh_linked_book_counted':
              if (call.params['revision'] == 3) {
                return const _Failure('refresh.stale');
              }
              expect(call.params, {
                'bookId': 8,
                'revision': 4,
                'details': details.toJson(),
              });
              final added = appended ? 0 : 1;
              appended = true;
              return {
                'added': added,
                'book': {
                  'id': 8,
                  'title': details.title,
                  'author': details.author,
                  'chapterCount': 3,
                  'unread': 1,
                  'downloaded': 2,
                  'chapter': 1,
                  'progress': 0.5,
                  'hasCover': false,
                  'favorite': true,
                  'lastRead': 122,
                },
              };
          }
          throw StateError('Unexpected linked book request');
        }),
      );
      final targets = await api.refreshTargets(db: db, bookIds: [8, 6, 3]);
      expect(targets.map((target) => target.bookId), [8, 3]);
      final target = targets.first;
      expect(target.sourceId, details.sourceId);
      expect(target.bookUrl, details.bookUrl);
      expect(target.revision, 4);
      Future<wire.RefreshResult> apply(int revision) =>
          api.refreshLinkedBookCounted(
            db: db,
            bookId: target.bookId,
            revision: revision,
            details: details,
          );
      final receipts = await Future.wait([
        apply(target.revision),
        apply(target.revision),
      ]);
      expect(receipts.map((receipt) => receipt.added), unorderedEquals([1, 0]));
      expect(receipts.map((receipt) => receipt.book.chapterCount), [3, 3]);
      await expectLater(
        apply(3),
        throwsA(
          isA<api.RpcFailure>().having(
            (e) => e.message,
            'code',
            'refresh.stale',
          ),
        ),
      );
    },
  );

  test(
    'EPUB export forwards the selected options without a device path',
    () async {
      api.configureHttpApi(
        _client((call) {
          expect(call.method, 'export_book_with_options');
          expect(call.params, {
            'id': 7,
            'options': {
              'includeCover': false,
              'includeToc': true,
              'numberedChapters': true,
              'relaxedSpacing': true,
            },
          });
          return base64Encode([80, 75]);
        }),
      );
      final data = await api.exportBookWithOptions(
        db: 'ignored',
        id: 7,
        options: wire.EpubOptions(
          includeCover: false,
          includeToc: true,
          numberedChapters: true,
          relaxedSpacing: true,
        ),
      );
      expect(data, [80, 75]);
    },
  );

  test('configured backups pass only a filename to the server', () async {
    final calls = <_Call>[];
    api.configureHttpApi(
      _client((call) {
        expect(call.method, 'backup_library_to_folder');
        expect(call.params.keys, ['name']);
        return call.params['name'] == 'bad-name'
            ? const _Failure('backup.name')
            : null;
      }, log: calls),
    );
    const name = 'Omnira-2026-12-19T150000123.nrb';
    expect(
      await api.backupLibraryToFolder(
        db: 'private-db',
        directory: 'private-folder',
        name: name,
        stageForAndroid: true,
      ),
      isNull,
    );
    expect(calls.single.params, {'name': name});
    await expectLater(
      api.backupLibraryToFolder(
        db: 'server',
        directory: '',
        name: 'bad-name',
        stageForAndroid: false,
      ),
      throwsA(
        isA<Object>().having(
          (e) => e.toString(),
          'code',
          contains('backup.name'),
        ),
      ),
    );
  });

  test('libraryActivityQuery encodes category scope and preserves legacy libraryActivity', () async {
    final calls = <_Call>[];
    api.configureHttpApi(
      _client(
        (call) => [
          {
            'bookId': 4,
            'index': 2,
            'title': 'Chapter 3',
            'time': 1234.5,
            'available': false,
            'wasRead': false,
          },
        ],
        log: calls,
      ),
    );
    final filtered = await api.libraryActivityQuery(
      db: 'ignored',
      query: const wire.ActivityQuery(
        history: false,
        offset: 10,
        limit: 60,
        scope: wire.ActivityScope.category,
        categoryId: 3,
      ),
    );
    expect(filtered.single.bookId, 4);
    expect(filtered.single.index, 2);
    expect(filtered.single.title, 'Chapter 3');
    expect(calls.single.method, 'library_activity_query');
    expect(calls.single.params, {
      'query': {
        'history': false,
        'offset': 10,
        'limit': 60,
        'scope': 'category',
        'categoryId': 3,
        'search': null,
        'groupByNovel': null,
        'since': null,
        'until': null,
      },
    });

    await api.libraryActivityQuery(
      db: 'ignored',
      query: const wire.ActivityQuery(
        history: false,
        offset: 0,
        limit: 60,
        scope: wire.ActivityScope.uncategorized,
      ),
    );
    expect(calls.last.params, {
      'query': {
        'history': false,
        'offset': 0,
        'limit': 60,
        'scope': 'uncategorized',
        'categoryId': null,
        'search': null,
        'groupByNovel': null,
        'since': null,
        'until': null,
      },
    });

    await api.libraryActivityQuery(
      db: 'ignored',
      query: const wire.ActivityQuery(
        history: true,
        offset: 0,
        limit: 20,
        scope: wire.ActivityScope.all,
        search: 'harbor',
        groupByNovel: true,
        since: 100.0,
        until: 200.0,
      ),
    );
    expect(calls.last.params, {
      'query': {
        'history': true,
        'offset': 0,
        'limit': 20,
        'scope': 'all',
        'categoryId': null,
        'search': 'harbor',
        'groupByNovel': true,
        'since': 100.0,
        'until': 200.0,
      },
    });

    await api.libraryActivity(
      db: 'ignored',
      history: true,
      offset: 0,
      limit: 5,
    );
    expect(calls.last.method, 'library_activity');
    expect(calls.last.params, {'history': true, 'offset': 0, 'limit': 5});

    await api.clearUpdates(db: 'ignored');
    expect(calls.last.method, 'clear_updates');
    expect(calls.last.params, isEmpty);

    await api.removeHistoryEntry(db: 'ignored', id: 4, index: 2);
    expect(calls.last.method, 'remove_history_entry');
    expect(calls.last.params, {'id': 4, 'index': 2});
  });
}

final class SocketFailure implements Exception {
  const SocketFailure();
  @override
  String toString() => 'SocketException: connection refused';
}
