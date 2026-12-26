import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library.dart'
    show EpubExportOptions;
import 'package:nextreader/features/reader/data/fonts/reader_font_store.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/domain/reader_fonts.dart';
import 'package:nextreader/features/speech/data/waveform.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

import '../test/speech/remote_checks.dart' show waveBytes;
import 'probe_pixel.dart';

void readerMediaTests() {
  testWidgets(
    'native backdrop changes only after review and stays outside backups',
    (_) async {
      final dir = await Directory.systemTemp.createTemp('reader-paper-');
      addTearDown(() => dir.delete(recursive: true));
      final db = '${dir.path}/library.sqlite3';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      await library.saveBook('Sail', 'River', [
        (title: 'Pier', text: 'Water.'),
      ]);
      expect(api.readerPaperOrigin, 'native');
      final png = await api.readerPaperPrepare(bytes: probePixel());
      expect(await api.readerPaperSelection(db: db), isNull);
      final saved = await api.readerPaperReplace(db: db, bytes: png);
      await library.releaseIdleConnections();
      expect(await api.readerPaperSelection(db: db), saved);
      expect(
        await api.readerPaperRead(db: db, expected: saved),
        orderedEquals(png),
      );
      final backup = await library.backupBytes();
      final dest = await Directory('${dir.path}/restored').create();
      final other = '${dest.path}/library.sqlite3';
      final restored = NativeLibrary(database: other);
      addTearDown(restored.releaseIdleConnections);
      await restored.restoreBytes('paper.nrb', backup, (_) async => true);
      expect((await restored.books()).single.title, 'Sail');
      expect(await api.readerPaperSelection(db: other), isNull);
      final next = await api.readerPaperReplace(
        db: db,
        expected: saved,
        bytes: png,
      );
      expect(next, isNot(saved));
      await expectLater(
        api.readerPaperRemove(db: db, expected: saved),
        throwsA(anything),
      );
      expect(await api.readerPaperSelection(db: db), next);
      await api.readerPaperRemove(db: db, expected: next);
      expect(await api.readerPaperSelection(db: db), isNull);
    },
  );

  testWidgets('illustrations survive native export, backup and reopen', (
    _,
  ) async {
    final dir = await Directory.systemTemp.createTemp('reader-panels-');
    addTearDown(() => dir.delete(recursive: true));
    NativeLibrary open(String name) {
      final library = NativeLibrary(database: '${dir.path}/$name.db');
      addTearDown(library.releaseIdleConnections);
      return library;
    }

    final file = File('${dir.path}/small.epub');
    await file.writeAsBytes(_illustratedBook());
    final shelf = open('shelf');
    final book = await shelf.importPath(file.path);
    await shelf.bookmark(book.id, 0, true);
    await shelf.position(book.id, 1, 0.5);
    await shelf.releaseIdleConnections();

    Future<Uint8List> inspect(
      NativeLibrary library, {
      required bool saved,
    }) async {
      final item = (await library.books()).single;
      expect(item.count, 2);
      if (saved) {
        expect(item.chapter, 1);
        expect(item.progress, 0.5);
        expect((await library.contents(item.id)).first.bookmarked, isTrue);
      }
      final opened = await library.openReading(item.id, 0);
      final mixed = opened.reading;
      expect(opened.translation, isNull);
      expect(opened.translationUnavailable, isFalse);
      expect(mixed.original.text, 'Blue 🌊 sky');
      final page = mixed.images!.items.single;
      expect(page.alt, 'Sea');
      expect(page.offset, 'Blue 🌊'.length);
      expect(page.preparedOffset, page.offset);
      final pictures = await library.readPrepared(item.id, 1);
      expect(pictures.original.text, isEmpty);
      final images = pictures.images!;
      expect(images.items.map((image) => image.alt), ['One', 'Two']);
      expect(images.items.map((image) => image.offset), [0, 0]);
      final last = images.items.last;
      await expectLater(
        library.readChapterImage(
          item.id,
          1,
          last.sequence,
          mixed.images!.revision,
        ),
        throwsA(anything),
      );
      final png = await library.readChapterImage(
        item.id,
        1,
        last.sequence,
        images.revision,
      );
      expect(png.length, last.bytes);
      expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      return png;
    }

    final reopened = open('shelf');
    final png = await inspect(reopened, saved: true);
    final backup = await reopened.backupBytes();
    final restored = open('restored');
    await restored.restoreBytes('boat.nrb', backup, (_) async => true);
    await restored.releaseIdleConnections();
    expect(await inspect(open('restored'), saved: true), orderedEquals(png));
    final copy = File('${dir.path}/copy.epub');
    await copy.writeAsBytes(
      await reopened.epubBytes(book.id, const EpubExportOptions()),
    );
    final imported = open('imported');
    await imported.importPath(copy.path);
    expect(await inspect(imported, saved: false), orderedEquals(png));
  });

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
      addTearDown(() => api.releaseIdleLibrary(db: database));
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
      const key = 'flutter.readerFont.v1';
      final selection = jsonEncode(jsonEncode(font.asSaved().encode()));
      await api.kvSet(
        db: database,
        key: key,
        valueType: 'String',
        valueJson: selection,
      );
      final previous = ReaderFont.restore({
        ...font.encode(),
        'digest': '0' * 64,
      })!;
      await files.deselect(previous);
      expect(
        (await api.kvGetAll(db: database))
            .singleWhere((row) => row.key == key)
            .valueJson,
        selection,
      );
      await fresh.deselect(font);
      expect(
        (await api.kvGetAll(db: database)).where((row) => row.key == key),
        isEmpty,
      );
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

// Gzipped two-chapter EPUB containing only XHTML and one 1×1 PNG.
// The same picture appears after a non-BMP character and twice at offset 0.
List<int> _illustratedBook() => gzip.decode(
  base64Decode(
    'H4sIAAAAAAAC/6VUO2/UQBC28yJKiGgihBCFcZMinDePIjrLZynRBXKKCKeQGrG213er'
    '+LHYay6hAjoQokFKQZMWCYkKhBA1BSUtlPwBSkpmz6+7VUIBPo09uzPf7Dcze9PdnZxa'
    'VPLnuhLjtzfESsgsSEhDwo8ZwYwF1MWcxhEiLHOWH1HWHUM+Od3/+B40IZdBbm8fbDY6'
    'ezeRG0cc04gkxlEYWNVKg1WUtvQsicwYpzQ1IxyS1OSuGTMSebGbhSTi5tDNrGC6bSVx'
    'zH0akLRWNT8LggbDvN/SGXYPcY8YMfN1LSQexQ2RQUsfzSEmDksbhesynKEj20IjkWva'
    '9nieX14nO59VRREyDzsjx1mFrj0kSQqntPQ1Y0UvE+1zzkyEBoOBQT3mG3HSQ2srKxtI'
    'ELUtqDP2MMe5u+m5FYJlSTD09lxEAiKqkqJVYxUBynNNTnlA7K0YcwtVS2EIcNTLgI5N'
    'oqGlWluoPAyOxRH1Scpti3ISatSDOulaPyE+KMZRn0Npzq3i0FxWr8I7Jd75Nzwr8cxg'
    'UW8cTUNIAIlt0a+afMqgVXkMgEKYPIEy7sieM0QW/qjomNTjV817b16CJuQCSFEIS7zO'
    'aOdgfdie1WazmacEjekT7NlW3oy7BFuo6AvKDU7sHdsWs7eCjGi/Tl88t2jY03DAWzp4'
    '61qauGX+yNbSw2OgCuAchsQZEuVvg69LJ6CdFJSd/6O8mfCzKVc070REolnbDgaxbPsL'
    '9fX1uQdt0IRMi3+UwDzr7t1amLs6B+uFzk57H76qkNkpeH+4dnECPvOd9ubB0XfX+31J'
    'UadVdenKT1+E7Gzvtd9t3X/a3VUnFpXzh1v5PBaRq1Eno+TBVqPMc8ecHEMeGnUMXR0b'
    'ITJQvok1cGayupcySL4LNejTZHUzZJDchRrEp4qedHenZ8TWDPy6wPuH6IXyB12vLr1B'
    'BgAA',
  ),
);
