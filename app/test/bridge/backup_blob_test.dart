import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/bridge/picked_file_upload.dart' as web;
import 'package:omnira/features/library/domain/library.dart';

import 'picked_document_fixture.dart';

void main() {
  test('a rejected portable upload waits for a fresh selection', () async {
    final sent = <int>[];
    Future<int> pick(int value) => web.withPickedFile<int>(
      PickedDocumentFixture(
        Stream.value(Uint8List.fromList([value])),
        name: 'private.NRB',
        size: 1,
      ),
      snapshot: true,
      local: (_) async => fail('Unexpected path'),
      bytes: (name, bytes) async {
        expect(name, 'snapshot.nrb');
        sent.add(bytes.single);
        if (sent.length == 1) throw RestoreIssue.storage;
        return bytes.single;
      },
    );
    await expectLater(pick(1), throwsA(same(RestoreIssue.storage)));
    expect(sent, [1]);
    expect(await pick(2), 2);
    expect(sent, [1, 2]);
  });

  group('browser backup picker', () {
    PickedDocumentFixture selected(String id) => PickedDocumentFixture(
      const Stream.empty(),
      size: 4,
      blob: 'blob:https://offline.invalid/$id',
    );

    test('a cancelled second upload cannot use a newer picker', () async {
      var active = true;
      final released = <Uri>[];
      final reviewing = Completer<void>();
      final resume = Completer<void>();
      final old = selected('old');
      final fresh = selected('fresh');
      final first = web.withPickedBackupBlob<bool>(
        old,
        current: () => active,
        release: released.add,
        local: (path) async {
          web.checkBackupUpload(path, 4);
          reviewing.complete();
          await resume.future;
          try {
            web.checkBackupUpload(path, 4);
          } on web.DocumentReadCancelled {
            // The HTTP adapter maps a failed fetch to this public issue.
            throw RestoreIssue.storage;
          }
          fail('Cancelled selection reached checked upload');
        },
      );
      await reviewing.future;
      active = false;
      final second = await web.withPickedBackupBlob<bool>(
        fresh,
        current: () => true,
        release: released.add,
        local: (path) async {
          resume.complete();
          expect(await first, isNull);
          expect(released, [old.uri]);
          web.checkBackupUpload(path, 4);
          return true;
        },
      );
      expect(second, isTrue);
      expect(released, [old.uri, fresh.uri]);
    });

    test('a truncated blob or failed upload releases its URL once', () async {
      final released = <Uri>[];
      for (final size in [3, 4]) {
        final file = selected('copy-$size');
        var uploads = 0;
        await expectLater(
          web.withPickedBackupBlob<bool>(
            file,
            release: released.add,
            local: (path) async {
              web.checkBackupUpload(path, size);
              uploads++;
              throw RestoreIssue.storage;
            },
          ),
          throwsA(same(RestoreIssue.storage)),
        );
        expect(uploads, size == 4 ? 1 : 0);
        expect(released, [file.uri]);
        released.clear();
      }
    });
  });
}
