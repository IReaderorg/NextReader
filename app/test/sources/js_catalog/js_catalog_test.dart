import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/js_catalog/js_catalog.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../registry.dart' show MemoryStore;

const _script = 'exports.default={id:"fixture.en"};';
const _origin = 'https://catalog.example.org';
const _bookKey = 'id/雪 ?%#opaque';
const _chapterKey = 'https://other.example.org/chapter?key=1#two';

Source _source({String module = 'fixture.en', int revision = 1}) {
  final url = Uri.parse('https://publisher.example.org/fixture.js');
  return Source(
    id: '1000000000301',
    name: 'Fixture',
    base: Uri.parse(_origin),
    language: 'en',
    version: revision,
    browse: null,
    search: null,
    summary: null,
    toc: null,
    chapters: const ChapterRules('', '', '', false),
    content: '',
    edition: ExtensionListing(
      format: ExtensionFormat.lnreader,
      id: '1000000000301',
      packageName: module,
      name: 'Fixture',
      version: '$revision',
      language: 'en',
      files: [url],
    ),
    script: ScriptIdentity(
      sha256: 'a' * 64,
      size: utf8.encode(_script).length,
      url: url,
      origins: const [_origin],
    ),
  );
}

class _Transport implements JsTransport {
  final calls = <Map<String, Object?>>[];
  final started = Completer<void>();
  final aborted = Completer<void>();
  Future<Object?> Function(String kind)? respond;

  @override
  Future<bool> available() async => true;

  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    final request =
        jsonDecode(utf8.decode(exchange.request)) as Map<String, Object?>;
    expect(request['id'], 'fixture.en');
    expect(request['script'], _script);
    expect(exchange.approvedOrigins, {_origin});
    final call = request['operation']! as Map<String, Object?>;
    calls.add(call);
    if (!started.isCompleted) started.complete();
    exchange.cancel.onCancel(() {
      if (!aborted.isCompleted) aborted.complete();
    });
    final kind = call['kind']! as String;
    final output =
        await respond?.call(kind) ??
        switch (kind) {
          'popular' || 'search' => {
            'Books': [
              {
                'name': '  Aloe  ',
                'path': _bookKey,
                'cover': 'https://other.example.org/image',
              },
              {'name': 'Duplicate', 'path': _bookKey},
            ],
          },
          'novel' => {
            'Novel': {
              'name': 'Aloe',
              'path': _bookKey,
              'author': ' Writer ',
              'summary': '<p>Summary &amp; notes</p><script>hidden</script>',
              'chapters': [
                {'name': 'One', 'path': _chapterKey, 'chapterNumber': 1},
                {'name': 'Copy', 'path': _chapterKey},
                {'name': 'Two', 'path': 'chapter:two'},
              ],
            },
          },
          'chapter' => {
            'Chapter':
                '<p>First &amp; last</p><div hidden>no</div><svg><text>no</text></svg>'
                '<iframe>no</iframe><script>no</script><style>no</style>'
                '<p>Second<br>Third<img src="https://other.example.org/probe"></p>',
          },
          _ => throw StateError('unexpected operation'),
        };
    final envelope = output is Map<String, Object?> && output['type'] == 'error'
        ? output
        : {'v': 1, 'type': 'result', 'output': output};
    return utf8.encode(jsonEncode(envelope));
  }
}

void main() {
  late SourceRegistry registry;
  late Source source;
  late _Transport transport;
  late JsWorker worker;
  late JsCatalog catalog;
  late int scriptReads;

  setUp(() async {
    source = _source();
    registry = SourceRegistry(MemoryStore());
    await registry.install([source], null);
    transport = _Transport();
    worker = JsWorker(
      transport: transport,
      broker: (_, _) async => throw StateError('No network in fixtures'),
    );
    scriptReads = 0;
    catalog = JsCatalog(
      registry: registry,
      worker: worker,
      readScript: (source) async {
        scriptReads++;
        return _script;
      },
    );
  });
  tearDown(() async {
    catalog.dispose();
    await worker.close();
  });

  test(
    'browse, search, details and plain chapter text retain exact opaque keys',
    () async {
      final book = (await catalog.browse(source, '', 2)).single;
      expect(book.title, 'Aloe');
      expect(book.url.origin, _origin);
      expect(book.url.hasQuery, isFalse);
      expect(book.url.hasFragment, isFalse);
      expect((await catalog.browse(source, '雪', 4)).single.url, book.url);
      final details = await catalog.details(source, book);
      expect(details.book.url, book.url);
      expect(details.book.author, 'Writer');
      expect(details.summary, 'Summary & notes');
      expect(details.chapters.map((c) => c.title), ['One', 'Two']);
      expect(details.chapters.first.url.origin, _origin);
      expect(
        details.chapters.first.url.toString(),
        isNot(contains('other.example.org')),
      );
      expect(
        await catalog.read(source, details.chapters.first),
        'First & last\n\nSecond\n\nThird',
      );
      expect(transport.calls, [
        {'kind': 'popular', 'page': 2, 'latest': false},
        {'kind': 'search', 'term': '雪', 'page': 4},
        {'kind': 'novel', 'path': _bookKey},
        {'kind': 'chapter', 'path': _chapterKey},
      ]);
      expect(scriptReads, 4);
    },
  );

  test(
    'rejects ordinary web URLs, modified keys and a book used as a chapter',
    () async {
      final book = (await catalog.browse(source, '', 1)).single;
      for (final invalid in [
        Uri.parse('$_origin/book'),
        book.url.replace(query: 'extra=true'),
        book.url.replace(fragment: 'x'),
        book.url.replace(host: 'other.example.org'),
        book.url.replace(path: '${book.url.path}%00'),
      ]) {
        await expectLater(
          catalog.details(source, (title: 'Bad', author: '', url: invalid)),
          throwsA(isA<SourceFailure>()),
        );
      }
      await expectLater(
        catalog.read(source, (title: 'Bad', url: book.url)),
        throwsA(isA<SourceFailure>()),
      );
      expect(transport.calls, hasLength(1));
      expect(scriptReads, 1);
    },
  );

  test(
    'origin requests become bounded review errors without retrying',
    () async {
      transport.respond = (_) async => {
        'v': 1,
        'type': 'error',
        'error': {'OriginRequired': 'https://assets.example.org'},
      };
      await expectLater(
        catalog.browse(source, '', 1),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.message,
            'origin',
            contains('https://assets.example.org'),
          ),
        ),
      );
      expect(transport.calls, hasLength(1));
      expect(source.script!.origins, [_origin]);
    },
  );

  test(
    'revoking a source cancels a running job and ignores delayed content',
    () async {
      final reply = Completer<Object?>();
      transport.respond = (_) => reply.future;
      final failed = expectLater(
        catalog.browse(source, '', 1),
        throwsA(isA<SourceFailure>()),
      );
      await transport.started.future;
      await registry.enable(source.id, false);
      await transport.aborted.future;
      reply.complete({'Books': <Object?>[]});
      await failed;
      await expectLater(
        catalog.browse(source, '', 1),
        throwsA(isA<SourceFailure>()),
      );
      expect(transport.calls, hasLength(1));
    },
  );

  test(
    'a replacement during local verification never starts an old job',
    () async {
      final local = Completer<String>();
      final loading = Completer<void>();
      final stale = JsCatalog(
        registry: registry,
        worker: worker,
        readScript: (_) {
          loading.complete();
          return local.future;
        },
      );
      addTearDown(stale.dispose);
      final failed = expectLater(
        stale.browse(source, '', 1),
        throwsA(isA<SourceFailure>()),
      );
      await loading.future;
      await registry.install([_source(revision: 2)], null);
      local.complete(_script);
      await failed;
      expect(transport.calls, isEmpty);
    },
  );

  test('rejects malformed metadata, oversized identities, and unusable chapter content', () async {
    final book = (await catalog.browse(source, '', 1)).single;
    final chapter = (await catalog.details(source, book)).chapters.first;
    transport.respond = (_) async => {
      'Chapter': '<script>no</script><p hidden>no</p>',
    };
    await expectLater(
      catalog.read(source, chapter),
      throwsA(isA<SourceFailure>()),
    );
    transport.respond = (_) async => {
      'Novel': {
        'name': 'Aloe',
        'path': _bookKey,
        'author': 7,
        'chapters': <Object?>[],
      },
    };
    await expectLater(
      catalog.details(source, book),
      throwsA(isA<SourceFailure>()),
    );
    transport.respond = (_) async => {
      'Books': [
        {'name': 'Too long', 'path': 'x' * 3500},
      ],
    };
    await expectLater(
      catalog.browse(source, '', 1),
      throwsA(isA<SourceFailure>()),
    );
  });

  test('stable keys follow the verified module across revisions, not hash collisions', () async {
    final before = (await catalog.browse(source, '', 1)).single;
    final update = _source(revision: 2);
    await registry.install([update], null);
    final after = (await catalog.browse(update, '', 1)).single;
    expect(after.url, before.url);
    expect((await catalog.details(update, before)).book.url, before.url);
    await registry.remove(update.id);
    final different = _source(module: 'different.en');
    await registry.install([different], null);
    await expectLater(
      catalog.details(different, before),
      throwsA(isA<SourceFailure>()),
    );
    expect(scriptReads, 3);
    expect(transport.calls, hasLength(3));
  });

  test(
    'dispose cancels current jobs and prevents another local script read',
    () async {
      final reply = Completer<Object?>();
      transport.respond = (_) => reply.future;
      final failed = expectLater(
        catalog.browse(source, '', 1),
        throwsA(isA<SourceFailure>()),
      );
      await transport.started.future;
      catalog.dispose();
      await transport.aborted.future;
      reply.complete({'Books': <Object?>[]});
      await failed;
      await expectLater(
        catalog.browse(source, '', 1),
        throwsA(isA<SourceFailure>()),
      );
      expect(scriptReads, 1);
    },
  );
}
