import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/script_files/native.dart';
import 'package:nextreader/features/sources/data/script_files/download.dart'
    show downloadScriptCover;
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:path/path.dart' as path;

final _origin = Uri.parse('https://publisher.example.org/plugins/fixture.js');
const _script = 'exports.default={id:"fixture",name:"雪"};';
final _bytes = utf8.encode(_script);

Future<ScriptIdentity> _identity(Uint8List bytes) async => ScriptIdentity(
  sha256: await scriptDigest(bytes),
  size: bytes.length,
  url: _origin,
  origins: const ['https://catalog.example.org'],
);

Source _source(ScriptIdentity identity) => Source(
  id: '1000000000661',
  name: 'Fixture',
  language: 'en',
  version: 1,
  base: Uri.parse(identity.origins.first),
  browse: null,
  search: null,
  summary: null,
  toc: null,
  chapters: const ChapterRules('', '', '', false),
  content: '',
  script: identity,
);

ScriptPage _page({
  int status = 200,
  String? location,
  String? type = 'application/javascript; charset=utf-8',
  String? encoding,
  int length = -1,
  List<List<int>>? chunks,
}) => (
  status: status,
  location: location,
  type: type,
  encoding: encoding,
  length: length,
  body: Stream.fromIterable(chunks ?? [_bytes]),
);

void main() {
  late Directory support;
  late NativeScriptFiles files;
  late List<Uri> calls;
  late ScriptPage Function(Uri) route;
  late int diskAccesses;
  late ScriptIdentity identity;
  final failed = throwsA(isA<SourceFailure>());

  setUp(() async {
    support = await Directory.systemTemp.createTemp('nextreader-scripts-test-');
    calls = [];
    diskAccesses = 0;
    route = (_) => _page();
    files = NativeScriptFiles(
      support: () async {
        diskAccesses++;
        return support;
      },
      visit: (url, remaining, read) {
        calls.add(url);
        expect(remaining.inMilliseconds, inInclusiveRange(1, 18000));
        return read(route(url));
      },
    );
    identity = await _identity(_bytes);
  });
  tearDown(() async {
    expect(path.basename(support.path), startsWith('nextreader-scripts-test-'));
    await support.delete(recursive: true);
  });

  test('script images stay on the approved origin and share the pinned direct GET, bounds and raster checks', () async {
    final source = _source(identity);
    final image = source.base.resolve('/covers/1');
    final jpeg = [255, 216, 255, 224];
    Future<Uint8List> fetch(Uri uri) => downloadScriptCover(
      source,
      uri,
      visit: (url, remaining, read) {
        calls.add(url);
        expect(remaining.inMilliseconds, inInclusiveRange(1, 5000));
        return read(route(url));
      },
    );
    route = (url) => url == image
        ? _page(status: 302, location: '1.jpg')
        : _page(type: 'image/jpeg', length: 4, chunks: [jpeg]);
    expect(await fetch(image), jpeg);
    expect(calls, [image, image.resolve('1.jpg')]);
    for (final page in [
      _page(status: 302, location: 'https://img.example.org/c.jpg'),
      _page(status: 302, location: '/.nextreader/ln1/secret'),
      _page(status: 302, location: '/covers/1'),
      _page(status: 403, type: 'image/jpeg', chunks: [jpeg]),
      _page(type: 'image/svg+xml', chunks: [jpeg]),
      _page(type: 'image/png', chunks: [jpeg]),
      _page(type: 'image/jpeg', encoding: 'gzip', chunks: [jpeg]),
      _page(type: 'image/jpeg', length: 5, chunks: [jpeg]),
      _page(type: 'image/jpeg', length: 4194305, chunks: [jpeg]),
      _page(type: 'image/jpeg', chunks: [jpeg, Uint8List(4194304)]),
    ]) {
      calls.clear();
      route = (_) => page;
      await expectLater(fetch(image), failed);
      expect(calls, [image]);
    }
    calls.clear();
    await expectLater(fetch(_origin), failed);
    await expectLater(
      fetch(source.base.resolve('/.nextreader/ln1/secret')),
      failed,
    );
    expect(calls, isEmpty);
    expect(diskAccesses, 0);
  });

  test('SHA-256 uses lowercase hex and exact original UTF-8 bytes', () async {
    expect(
      await scriptDigest(utf8.encode('abc')),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(identity.size, greaterThan(_script.length));
  });

  test(
    'review follows bounded same-origin redirects without touching storage',
    () async {
      route = (url) => url == _origin
          ? _page(status: 302, location: '../another.js')
          : _page(
              type: 'text/plain',
              chunks: [_bytes.sublist(0, 5), _bytes.sublist(5)],
            );
      expect(await files.fetch(_origin), _bytes);
      expect(calls, [_origin, _origin.resolve('/another.js')]);
      expect(diskAccesses, 0);
      expect(await support.list().isEmpty, isTrue);
    },
  );

  test(
    'rejects host changes, redirect loops and non-public script origins',
    () async {
      for (final url in [
        Uri.parse('http://publisher.example.org/a.js'),
        Uri.parse('https://127.0.0.1/a.js'),
        Uri.parse('https://user@publisher.example.org/a.js'),
        Uri.parse('https://a.internal/a.js'),
      ]) {
        await expectLater(files.fetch(url), failed);
      }
      expect(calls, isEmpty);
      for (final target in [
        'https://foreign.example.org/file.js',
        '//foreign.example.org/',
        '/plugins/fixture.js',
      ]) {
        calls.clear();
        route = (_) => _page(status: 307, location: target);
        await expectLater(files.fetch(_origin), failed);
        expect(calls, [_origin]);
      }
      expect(diskAccesses, 0);
    },
  );

  test(
    'declared sizes, streamed overflow, wrong MIME and invalid text all fail',
    () async {
      for (final page in [
        _page(status: 401),
        _page(type: null),
        _page(type: 'text/html'),
        _page(type: 'application/octet-stream'),
        _page(type: 'text/javascript; charset=shift_jis'),
        _page(encoding: 'gzip'),
        _page(length: ScriptIdentity.maxBytes + 1),
        _page(
          chunks: [
            Uint8List(ScriptIdentity.maxBytes),
            [1],
          ],
        ),
        _page(
          chunks: [
            [0xc0, 0xaf],
          ],
        ),
        _page(
          chunks: [
            [0],
          ],
        ),
        _page(chunks: [utf8.encode(' <html>sign in</html>')]),
        _page(chunks: [utf8.encode('   ')]),
      ]) {
        route = (_) => page;
        await expectLater(files.fetch(_origin), failed);
      }
      expect(diskAccesses, 0);
    },
  );

  test(
    'approval stores a byte snapshot once, verifies reads and has no network',
    () async {
      final mutable = Uint8List.fromList(_bytes);
      final save = files.save(identity, mutable);
      mutable[0] ^= 1;
      await save;
      await Future.wait([
        files.save(identity, _bytes),
        files.save(identity, _bytes),
      ]);
      expect(await files.readScript(_source(identity)), _script);
      await expectLater(files.save(identity, mutable), failed);
      await expectLater(files.save(identity, Uint8List(1)), failed);
      expect(await files.readScript(_source(identity)), _script);
      final contents = await support
          .list(recursive: true)
          .where((e) => e is File)
          .toList();
      expect(contents, hasLength(1));
      expect(path.basename(contents.single.path), '${identity.sha256}.nrs');
      expect(calls, isEmpty);
    },
  );

  test(
    'no invalid bytes, wrong digests or corrupt cache content can run',
    () async {
      await expectLater(files.readScript(_source(identity)), failed);
      final malformed = Uint8List.fromList([0xc0, 0xaf]);
      await expectLater(
        files.save(await _identity(malformed), malformed),
        failed,
      );
      await files.save(identity, _bytes);
      final cached =
          (await support.list(recursive: true).where((e) => e is File).toList())
                  .single
              as File;
      final tampered = await cached.readAsBytes();
      tampered[tampered.length - 1] ^= 1;
      await cached.writeAsBytes(tampered);
      await expectLater(files.readScript(_source(identity)), failed);
      await cached.writeAsBytes(_bytes);
      await expectLater(files.readScript(_source(identity)), failed);
      await expectLater(files.save(identity, _bytes), failed);
      expect(
        await cached.readAsBytes(),
        _bytes,
        reason: 'unmanaged data must not be replaced',
      );
      expect(calls, isEmpty);
    },
  );

  test(
    'collection only removes verified unreferenced records and never recurses',
    () async {
      final other = utf8.encode('exports.default={id:"second"};');
      final retained = await _identity(other);
      await files.save(identity, _bytes);
      await files.save(retained, other);
      final dir = (await support.list().toList()).single as Directory;
      final unknown = File(path.join(dir.path, '${'f' * 64}.nrs'));
      final unrelated = File(path.join(dir.path, 'notes.txt'));
      final nested = Directory(path.join(dir.path, 'nested'));
      await unknown.writeAsString('unmanaged');
      await unrelated.writeAsString('untouched');
      await nested.create();
      final nestedFile = await File(
        path.join(nested.path, '${identity.sha256}.nrs'),
      ).writeAsString('nested');
      await expectLater(files.collect({'../bad'}), failed);
      expect(await files.readScript(_source(identity)), _script);
      await files.collect({retained.sha256});
      await expectLater(files.readScript(_source(identity)), failed);
      expect(await files.readScript(_source(retained)), utf8.decode(other));
      expect(await unknown.readAsString(), 'unmanaged');
      expect(await unrelated.readAsString(), 'untouched');
      expect(await nestedFile.readAsString(), 'nested');
      expect(calls, isEmpty);
    },
  );
}
