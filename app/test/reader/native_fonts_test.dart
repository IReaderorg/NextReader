import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/data/fonts/reader_font_store.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';

void main() {
  test(
    'cancel and oversize input never register a font or touch the engine',
    () async {
      Stream<List<int>>? selection;
      var registrations = 0;
      final files = ReaderFontStore(
        pick: () async => selection,
        register: (font, bytes) async {
          registrations++;
        },
      );
      expect(await files.importFont(), isNull);
      selection = Stream.fromIterable([
        Uint8List(ReaderFont.maxBytes),
        Uint8List(1),
      ]);
      await expectLater(
        files.importFont(),
        throwsA(
          isA<ReaderFontFailure>().having(
            (error) => error.operation,
            'operation',
            ReaderFontOperation.pick,
          ),
        ),
      );
      expect(registrations, 0);
    },
  );

  test('retains the original picker error but keeps private text out of diagnostics', () async {
    final cause = StateError('private filename');
    final files = ReaderFontStore(pick: () async => throw cause);
    await expectLater(
      files.importFont(),
      throwsA(
        isA<ReaderFontFailure>()
            .having((error) => error.cause, 'cause', same(cause))
            .having(
              (error) => error.toString(),
              'safe message',
              isNot(contains('private')),
            ),
      ),
    );
  });
}
