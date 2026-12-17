import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_covers.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';
import 'source_library_test.dart' show Store, TestCatalog;

class _Previews extends PreviewLibrary implements CoverRenderer {
  int decoded = 0;
  @override
  Future<Uint8List> thumbnail(Uint8List bytes) async {
    decoded++;
    if (bytes.first == 0) throw StateError('invalid');
    return Uint8List.fromList([bytes.first, 42]);
  }
}

void main() {
  test('visible covers share two bounded workers, renderer results are cached only for a live installation', () async {
    final registry = SourceRegistry(Store());
    final source = decodeSources(sourceJson).sources.single;
    await registry.install([source], null);
    final library = _Previews();
    final gate = Completer<void>();
    int active = 0, peak = 0, calls = 0;
    final covers = SourceCovers((s, url) async {
      calls++;
      active++;
      if (active > peak) peak = active;
      await gate.future;
      active--;
      return Uint8List.fromList([int.parse(url.pathSegments.last)]);
    });
    final service = SourceLibrary(
      library,
      registry,
      TestCatalog(),
      QueuePreferences(null),
      covers: covers,
    );
    addTearDown(service.dispose);
    Uri book(int id) => source.base.resolve('book/$id');
    for (int i = 0; i < 9; i++) {
      covers.remember(source, book(i), source.base.resolve('image/$i'));
    }
    final tasks = [
      for (int i = 1; i < 9; i++) service.previewCover(source, book(i)),
    ];
    final duplicate = service.previewCover(source, book(1));
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
    gate.complete();
    final results = await Future.wait(tasks);
    expect(await duplicate, [1, 42]);
    expect(results.last, [8, 42]);
    expect(peak, 2);
    expect(calls, 8);
    expect(library.decoded, 8);
    expect(await service.previewCover(source, book(5)), [5, 42]);
    expect(calls, 8);
    expect(await service.previewCover(source, book(0)), isNull);
    await registry.enable(source.id, false);
    expect(await service.previewCover(source, book(5)), isNull);
    await registry.enable(source.id, true);
    expect(await service.previewCover(source, book(5)), [5, 42]);
    expect(calls, 10);
  });
  test('a saved book accepts an installed same-origin cover and drops a late revoked response', () async {
    final registry = SourceRegistry(Store());
    final source = decodeSources(sourceJson).sources.single;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final started = Completer<void>();
    final reply = Completer<Uint8List>();
    final requested = <Uri>[];
    final covers = SourceCovers((source, uri) async {
      requested.add(uri);
      if (!started.isCompleted) {
        started.complete();
        return reply.future;
      }
      return Uint8List.fromList([12, 13, 14]);
    });
    final linked = SourceLibrary(
      library,
      registry,
      catalog,
      QueuePreferences(null),
      covers: covers,
    );
    addTearDown(linked.dispose);
    final url = catalog.book.url;
    final cover = url.resolve('/wave.jpg');
    covers.remember(
      source,
      url,
      Uri.parse('https://elsewhere.example.org/cover.jpg'),
    );
    await linked.save(source, catalog.current, []);
    expect(requested, isEmpty);
    covers.remember(source, url, cover);
    final saving = linked.save(source, catalog.current, []);
    await started.future.timeout(const Duration(seconds: 5));
    await registry.enable(source.id, false);
    reply.complete(Uint8List.fromList([2, 3, 4]));
    final saved = await saving;
    expect(requested, [cover]);
    expect(await library.cover(saved.id), isNull);
    await registry.enable(source.id, true);
    covers.remember(source, url, cover);
    await linked.refresh(saved.id);
    expect(await library.cover(saved.id), [12, 13, 14]);
    expect(requested, [cover, cover]);
  });
}
