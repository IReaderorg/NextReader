import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/source_covers.dart';
import 'package:nextreader/features/sources/data/js_catalog/js_catalog.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../registry.dart' show MemoryStore;

const _id = '3970612267773145070';
const _package = 'ireader.synthetic.en';
const _code = 'function initFixture(){return {registered:true}}';

Source _source({String id = _id, String package = _package, bool ln = false}) {
  final repository = Uri.parse(
    'https://publisher.example.org/repov2/js/js-index.min.json',
  );
  final file = Uri.parse('sources-bundle.js');
  final url = repository.resolveUri(file);
  return Source.scripted(
    ExtensionListing(
      id: id,
      name: 'Synthetic',
      packageName: package,
      format: ln ? ExtensionFormat.lnreader : ExtensionFormat.ireaderJs,
      version: '2.21',
      code: 21,
      language: 'en',
      files: [ln ? url : file],
      initializer: ln ? null : 'initFixture',
    ),
    ScriptIdentity(
      sha256: 'a' * 64,
      size: utf8.encode(_code).length,
      url: url,
      origins: const ['https://catalog.example.org'],
    ),
    repository: repository,
  );
}

final class _Capture implements JsTransport {
  final calls = <Map<String, Object?>>[];
  Object? artwork = '/catalog.png';
  @override
  Future<bool> available() async => true;
  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    final request =
        jsonDecode(utf8.decode(exchange.request)) as Map<String, Object?>;
    calls.add(request);
    final operation = request['operation']! as Map<String, Object?>;
    final output = switch (operation['kind']) {
      'search' || 'popular' => {
        'Books': [
          {'name': 'Book', 'path': 'key?one', 'cover': artwork},
        ],
      },
      'novel' => {
        'Novel': {
          'name': 'Book',
          'path': 'key?one',
          'cover': 'https://catalog.example.org/detail.jpg',
          'chapters': [
            {'name': 'One', 'path': 'index#1'},
          ],
        },
      },
      'chapter' => {'Chapter': '<p>synthetic</p>'},
      _ => throw StateError('unexpected operation'),
    };
    return utf8.encode(
      jsonEncode({'v': 1, 'type': 'result', 'output': output}),
    );
  }
}

void main() {
  test('optional cover hints use a granted website and never request the opaque book URL for either ABI', () async {
    for (final ln in [false, true]) {
      final source = _source(ln: ln);
      final registry = SourceRegistry(MemoryStore());
      await registry.install([source], null);
      final transport = _Capture();
      final worker = JsWorker(transport: transport);
      final requests = <Uri>[];
      final covers = SourceCovers((_, uri) async {
        requests.add(uri);
        return Uint8List.fromList([10]);
      });
      final catalog = JsCatalog(
        registry: registry,
        worker: worker,
        readScript: (_) async => _code,
        onCover: covers.remember,
      );
      addTearDown(() async {
        catalog.dispose();
        await worker.close();
      });
      for (final invalid in [
        42,
        'https://wrong.example.org/unapproved',
        '//other.example.org/o',
        'http://catalog.example.org/',
        'data:image/png;base64,QQ==',
        '/.nextreader/irjs1/private',
        '/%2Enextreader/ln1',
        '/.nextreader%2fhidden',
        'https://foo@catalog.example.org/',
        'https://catalog.example.org#fragment',
      ]) {
        transport.artwork = invalid;
        final result = (await catalog.browse(source, 'query', 1)).single;
        expect(
          covers.imageFor(source, result.url),
          isNull,
          reason: invalid.toString(),
        );
      }
      transport.artwork = '/catalog.png';
      final book = (await catalog.browseOrdered(
        source,
        SourceOrder.latest,
        1,
      )).single;
      expect(
        covers.imageFor(source, book.url),
        source.base.resolve('/catalog.png'),
      );
      final details = await catalog.details(source, book);
      final image = covers.imageFor(source, details.book.url);
      expect(image, source.base.resolve('/detail.jpg'));
      expect(requests, isEmpty);
      await covers.fetch(source, image!);
      expect(requests, [image]);
      covers.remember(source, book.url, book.url);
      expect(covers.imageFor(source, book.url), image);
      await expectLater(
        covers.fetch(source, book.url),
        throwsA(isA<FormatException>()),
      );
      expect(requests, [image]);
    }
  });
  test('both JS formats receive latest and popular with the chosen page and strict order validation', () async {
    for (final ln in [false, true]) {
      final registry = SourceRegistry(MemoryStore());
      final transport = _Capture();
      final worker = JsWorker(transport: transport);
      final catalog = JsCatalog(
        registry: registry,
        worker: worker,
        readScript: (_) async => _code,
      );
      addTearDown(() async {
        catalog.dispose();
        await worker.close();
      });
      final source = _source(ln: ln);
      await registry.install([source], null);
      expect(source.orders, [SourceOrder.popular, SourceOrder.latest]);
      await catalog.browseOrdered(source, SourceOrder.latest, 3);
      await catalog.browseOrdered(source, SourceOrder.popular, 1);
      await expectLater(
        catalog.browseOrdered(source, SourceOrder.rating, 1),
        throwsA(isA<SourceFailure>()),
      );
      expect(transport.calls.map((call) => call['operation']), [
        {'kind': 'popular', 'page': 3, 'latest': true},
        {'kind': 'popular', 'page': 1, 'latest': false},
      ]);
    }
  });
  test('scripted IReader catalog calls the exact module ID and isolates opaque links by ABI, package and source', () async {
    final registry = SourceRegistry(MemoryStore());
    final transport = _Capture();
    final worker = JsWorker(transport: transport);
    final catalog = JsCatalog(
      registry: registry,
      worker: worker,
      readScript: (_) async => _code,
    );
    addTearDown(() async {
      catalog.dispose();
      await worker.close();
    });
    final original = _source();
    await registry.install([original], null);
    final book = (await catalog.browse(original, 'snow', 2)).single;
    final chapter = (await catalog.details(original, book)).chapters.single;
    expect(await catalog.read(original, chapter), 'synthetic');
    expect(transport.calls, hasLength(3));
    for (final call in transport.calls) {
      expect(call['id'], _id);
      expect(call['initFunction'], 'initFixture');
      expect(call['origins'], ['https://catalog.example.org']);
    }
    for (final different in [
      _source(package: 'ireader.other.en'),
      _source(id: '3970612267773145071'),
      _source(ln: true),
    ]) {
      await registry.remove(original.id);
      await registry.install([different], null);
      expect(
        (await catalog.browse(different, '', 1)).single.url,
        isNot(book.url),
      );
      await expectLater(
        catalog.details(different, book),
        throwsA(isA<SourceFailure>()),
      );
      await expectLater(
        catalog.read(different, chapter),
        throwsA(isA<SourceFailure>()),
      );
    }
  });
}
