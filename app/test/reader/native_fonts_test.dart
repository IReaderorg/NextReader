import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/data/fonts/native.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';

void main() {
  test('only verified local files activate and removing a choice keeps the original file', () async {
    final support = await Directory.systemTemp.createTemp('nextreader-face-');
    addTearDown(() async {
      final parent = await support.parent.resolveSymbolicLinks();
      final temp = await Directory.systemTemp.resolveSymbolicLinks();
      if (parent == temp &&
          support.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .last
              .startsWith('nextreader-face-')) {
        await support.delete(recursive: true);
      }
    });
    final data = await File('assets/fonts/Lora.ttf').readAsBytes();
    Stream<List<int>>? source;
    final registered = <String>[];
    NativeReaderFonts session() => NativeReaderFonts(
      support: () async => support,
      pick: () async => source,
      register: (font, bytes) async {
        expect(bytes, orderedEquals(data));
        registered.add(font.family);
      },
    );
    final files = session();
    expect(await files.importFont(), isNull);
    source = Stream.value(Uint8List(6));
    await expectLater(files.importFont(), throwsA(isA<ReaderFontFailure>()));
    expect(registered, isEmpty);
    source = Stream.value(data);
    final font = (await files.importFont())!;
    expect(registered, [font.family]);
    await files.activate(font);
    expect(registered, hasLength(1));
    final saved = File('${support.path}/reader-fonts-v1/${font.digest}.nrf');
    final prior = await saved.readAsBytes();
    await files.collect(font);
    expect(await saved.exists(), isTrue);
    final fresh = session();
    await fresh.activate(font);
    expect(registered, hasLength(2));
    await saved.writeAsBytes(
      Uint8List.fromList(prior)..[prior.length - 1] ^= 1,
    );
    await expectLater(
      session().activate(font),
      throwsA(isA<ReaderFontFailure>()),
    );
    expect(registered, hasLength(2));
    await files.collect(null);
    expect(await saved.exists(), isTrue);
    await saved.writeAsBytes(prior);
    await files.collect(null);
    expect(await saved.exists(), isFalse);
    expect(await File('assets/fonts/Lora.ttf').length(), font.size);
    await expectLater(
      session().activate(font),
      throwsA(isA<ReaderFontFailure>()),
    );
  });
}
