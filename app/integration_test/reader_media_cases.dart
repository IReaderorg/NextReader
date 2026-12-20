import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/data/fonts/reader_font_store.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/domain/reader_fonts.dart';
import 'package:nextreader/features/speech/data/waveform.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

import '../test/speech/remote_checks.dart' show waveBytes;

void readerMediaTests() {
  testWidgets('Rust checks bounded wave headers and the real payload size', (
    _,
  ) async {
    final playable = waveBytes(size: 120000);
    await validateWave(playable);
    for (final bad in [
      waveBytes(size: 0),
      waveBytes(size: 3),
      waveBytes()..[20] = 3,
      waveBytes()..[40] = 255,
      waveBytes()..[4] = 0,
      waveBytes(size: 3200000),
      Uint8List.sublistView(playable, 0, playable.length - 1),
    ]) {
      await expectLater(validateWave(bad), throwsA(isA<SynthesisFailure>()));
    }
  });
  testWidgets(
    'only verified local files activate and removing a choice keeps the original file',
    (_) async {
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
      const asset = 'assets/fonts/Lora.ttf';
      final data = Uint8List.sublistView(await rootBundle.load(asset));
      Stream<List<int>>? source;
      final registered = <String>[];
      final database = '${support.path}/library.sqlite3';
      ReaderFontStore session() => ReaderFontStore(
        database: database,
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
      // Use the actual Flutter loader once. Remaining checks count registrations.
      await ReaderFontStore(database: database).activate(font);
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
      final rejection = StateError('renderer rejected font');
      final failed = ReaderFonts(
        files: ReaderFontStore(
          database: database,
          pick: () async => Stream.value(data),
          register: (_, _) async => throw rejection,
        ),
        record: null,
        changed: () {},
        persist: (_) async =>
            fail('Rejected face must not become a preference'),
      );
      await expectLater(
        failed.choose(),
        throwsA(
          isA<ReaderFontFailure>().having(
            (error) => error.cause,
            'renderer',
            same(rejection),
          ),
        ),
      );
      expect(failed.active, isNull);
      expect(await saved.exists(), isFalse);
      expect((await rootBundle.load(asset)).lengthInBytes, font.size);
      await expectLater(
        session().activate(font),
        throwsA(isA<ReaderFontFailure>()),
      );
    },
  );
}
