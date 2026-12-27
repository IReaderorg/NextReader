import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/bridge/picked_file.dart';

class _Archive extends NativeLibrary {
  _Archive(DocumentSaver saver) : super(saver: saver);

  final data = Uint8List.fromList([0x4e, 0x52, 0x42, 0x01]);
  @override
  Future<Uint8List> backupBytes() async => data;
}

void main() {
  for (final browser in [true, false]) {
    test('revoked export never opens a destination (web $browser)', () async {
      var saves = 0;
      final library = _Archive(
        DocumentSaver(
          browser: browser,
          save: ({required fileName, required bytes, required mimeType}) async {
            saves++;
            return null;
          },
        ),
      );
      var approved = true;
      final pending = library.backup(stillApproved: () => approved);
      approved = false;
      expect(await pending, isFalse);
      expect(saves, 0);
    });

    test(
      'backup hands off bytes exactly once before reporting success (web $browser)',
      () async {
        final names = <String>[];
        Uint8List? received;
        final library = _Archive(
          DocumentSaver(
            browser: browser,
            save:
                ({required fileName, required bytes, required mimeType}) async {
                  expect(mimeType, 'application/octet-stream');
                  names.add(fileName);
                  received = bytes;
                  return null;
                },
          ),
        );
        expect(await library.backup(), browser);
        expect(received, same(library.data));
        expect(
          names.single,
          matches(RegExp(r'^Omnira-\d{4}-\d{2}-\d{2}\.nrb$')),
        );
      },
    );
  }

  test('browser download failures propagate to the backup page', () async {
    final library = _Archive(
      DocumentSaver(
        browser: true,
        save: ({required fileName, required bytes, required mimeType}) async =>
            throw StateError('blocked'),
      ),
    );
    await expectLater(library.backup(), throwsStateError);
  });
}
