import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart'
    show MethodChannel, PlatformException, MissingPluginException;
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/bridge/picked_file.dart';
import 'package:omnira/bridge/picked_file_io.dart' as native;
import 'package:omnira/bridge/picked_file_upload.dart' as web;
import 'package:omnira/features/library/domain/library.dart';

import 'picked_document_fixture.dart';

// Drain the large native test without storing 128 MiB. The small cases below
// exercise the actual snapshot, including cleanup after an interrupted stream.
class _DiscardFile extends Fake implements File {
  _DiscardFile(this.path, {this.onClose, this.onWrite});
  final FutureOr<void> Function()? onClose;
  final void Function()? onWrite;

  @override
  final String path;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    expect(mode, FileMode.write);
    return _SnapshotHandle(onWrite, onClose);
  }

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _DiscardSink();
}

class _SnapshotHandle extends Fake implements RandomAccessFile {
  _SnapshotHandle(this.onWrite, this.onClose);
  final void Function()? onWrite;
  final FutureOr<void> Function()? onClose;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    onWrite?.call();
    return this;
  }

  @override
  Future<void> close() async {
    await onClose?.call();
  }
}

class _DiscardSink extends Fake implements IOSink {
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();
  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const provider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('reader-pick-');
    messenger.setMockMethodCallHandler(provider, (call) async {
      expect(call.method, 'getTemporaryDirectory');
      return root.path;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(provider, null);
    await root.delete(recursive: true);
  });

  for (final browser in [false, true]) {
    final pick = browser
        ? web.withPickedFile<void>
        : native.withPickedFile<void>;
    for (final backup in [false, true]) {
      test(
        'stream limit cancels at 128 MiB + 1 (browser $browser, backup $backup)',
        () async {
          var closed = false;
          var chunks = 0;
          Stream<Uint8List> content() async* {
            try {
              final block = Uint8List(1024 * 1024);
              for (var n = 0; n < 128; n++) {
                chunks++;
                yield block;
              }
              chunks++;
              yield Uint8List(1);
              chunks++;
            } finally {
              closed = true;
            }
          }

          await expectLater(
            IOOverrides.runZoned(
              () => pick(
                PickedDocumentFixture(
                  content(),
                  name: backup ? 'copy.nrb' : 'book.epub',
                ),
                snapshot: backup,
                local: (_) async => fail('No review'),
                bytes: (_, _) async => fail('No upload'),
              ),
              createFile: _DiscardFile.new,
            ),
            throwsA(
              backup
                  ? same(RestoreIssue.limit)
                  : isA<BookImportFailure>()
                        .having(
                          (error) => error.issue,
                          'issue',
                          BookImportIssue.fileLimit,
                        )
                        .having((error) => error.cause, 'cause', 'book.limit'),
            ),
          );
          expect(chunks, 129);
          expect(closed, isTrue);
          expect(await root.list().isEmpty, isTrue);
        },
      );
    }

    test(
      'cancellation on the final slice stops handoff (browser $browser)',
      () async {
        var active = true;
        Stream<Uint8List> content() async* {
          yield Uint8List(4);
          active = false;
        }

        await expectLater(
          pick(
            PickedDocumentFixture(content(), name: 'copy.nrb', size: 4),
            snapshot: true,
            current: () => active,
            local: (_) async => fail('Cancelled snapshot'),
            bytes: (_, _) async => fail('Cancelled upload'),
          ),
          throwsA(isA<web.DocumentReadCancelled>()),
        );
        expect(await root.list().isEmpty, isTrue);
      },
    );

    test(
      'a missing final slice never reaches review (browser $browser)',
      () async {
        await expectLater(
          pick(
            PickedDocumentFixture(
              Stream.value(Uint8List(3)),
              name: 'copy.nrb',
              size: 4,
            ),
            snapshot: true,
            local: (_) async => fail('Truncated snapshot'),
            bytes: (_, _) async => fail('Truncated upload'),
          ),
          throwsA(same(RestoreIssue.storage)),
        );
        expect(await root.list().isEmpty, isTrue);
      },
    );

    test(
      'an interrupted stream retains its cause (browser $browser)',
      () async {
        const error = FormatException('fixture interrupted');
        Stream<Uint8List> content() async* {
          yield Uint8List(4);
          throw error;
        }

        await expectLater(
          pick(
            PickedDocumentFixture(content()),
            snapshot: true,
            local: (_) async => fail('No review'),
            bytes: (_, _) async => fail('No upload'),
          ),
          throwsA(same(error)),
        );
        expect(await root.list().isEmpty, isTrue);
      },
    );
  }

  test(
    'a failed snapshot write closes the handle before private cleanup',
    () async {
      var writes = 0;
      var closes = 0;
      var cancelled = false;
      final progress = <int?>[];
      Stream<Uint8List> content() async* {
        try {
          yield Uint8List(3);
          yield Uint8List(3);
          fail('Read past the rejected final slice');
        } finally {
          cancelled = true;
        }
      }

      await expectLater(
        IOOverrides.runZoned(
          () => native.withPickedFile<void>(
            PickedDocumentFixture(content(), size: 6),
            snapshot: true,
            backupProgress: progress.add,
            local: (_) async => fail('Partial snapshot reached review'),
            bytes: (_, _) async => fail('Unexpected upload'),
          ),
          createFile: (path) => _DiscardFile(
            path,
            onWrite: () {
              if (++writes == 2) {
                throw const FileSystemException(
                  'full',
                  '',
                  OSError('full', 28),
                );
              }
            },
            onClose: () async {
              expect(await Directory(path).parent.exists(), isTrue);
              closes++;
            },
          ),
        ),
        throwsA(same(RestoreIssue.storage)),
      );
      expect(writes, 2);
      expect(cancelled, isTrue);
      expect(closes, 1);
      expect(progress, isNot(contains(100)));
      expect(await root.list().isEmpty, isTrue);
    },
  );

  test('late close failure cannot replace a cancelled backup read', () async {
    var active = true;
    var closes = 0;
    await expectLater(
      IOOverrides.runZoned(
        () => native.withPickedFile<void>(
          PickedDocumentFixture(
            Stream.fromIterable([Uint8List(2), Uint8List(2)]),
          ),
          snapshot: true,
          current: () => active,
          local: (_) async => fail('Cancelled snapshot reached review'),
          bytes: (_, _) async => fail('Unexpected upload'),
        ),
        createFile: (path) => _DiscardFile(
          path,
          onWrite: () => active = false,
          onClose: () {
            closes++;
            throw const FileSystemException('aborted');
          },
        ),
      ),
      throwsA(isA<web.DocumentReadCancelled>()),
    );
    expect(closes, 1);
    expect(await root.list().isEmpty, isTrue);
  });

  test(
    'staging directory or final write failure allows a clean retry',
    () async {
      final progress = <int?>[];
      var reviews = 0;
      Future<int> pick() => native.withPickedFile<int>(
        PickedDocumentFixture(Stream.value(Uint8List(3)), size: 3),
        snapshot: true,
        backupProgress: progress.add,
        local: (path) {
          reviews++;
          return File(path).length();
        },
        bytes: (_, _) async => fail('Unexpected upload'),
      );

      messenger.setMockMethodCallHandler(provider, (_) async => null);
      await expectLater(pick(), throwsA(same(RestoreIssue.storage)));
      final blocked = await File.fromUri(root.uri.resolve('blocked')).create();
      messenger.setMockMethodCallHandler(provider, (_) async => blocked.path);
      await expectLater(pick(), throwsA(same(RestoreIssue.storage)));
      await blocked.delete();
      messenger.setMockMethodCallHandler(provider, (_) async => root.path);
      var closes = 0;
      await expectLater(
        IOOverrides.runZoned(
          pick,
          createFile: (path) => _DiscardFile(
            path,
            onClose: () {
              closes++;
              throw const FileSystemException(
                'private',
                '',
                OSError('full', 28),
              );
            },
          ),
        ),
        throwsA(same(RestoreIssue.storage)),
      );
      expect(closes, 1);
      expect(reviews, 0);
      expect(progress, isNot(contains(100)));
      expect(await root.list().isEmpty, isTrue);
      expect(await pick(), 3);
      expect(reviews, 1);
      expect(progress.last, 100);
      expect(await root.list().isEmpty, isTrue);
    },
  );

  test('large legacy inputs stream to a private snapshot with a separate 2 GiB ceiling', () async {
    for (final overflow in [false, true]) {
      final block = Uint8List(1024 * 1024);
      var chunks = 0;
      Stream<Uint8List> content() async* {
        final count = overflow ? 2048 : 129;
        for (var i = 0; i < count; i++) {
          chunks++;
          yield block;
        }
        if (overflow) {
          yield Uint8List(1);
          fail('Read past the first excess byte');
        }
      }

      final result = IOOverrides.runZoned(
        () => native.withPickedFile<int>(
          PickedDocumentFixture(content(), name: 'library.zip'),
          snapshot: true,
          local: (path) async => chunks,
          bytes: (_, _) async => fail('Never buffer legacy files'),
        ),
        createFile: _DiscardFile.new,
      );
      if (overflow) {
        await expectLater(result, throwsA(same(RestoreIssue.limit)));
      } else {
        expect(await result, 129);
      }
      expect(await root.list().isEmpty, isTrue);
    }
  });

  test(
    'cancelling during a legacy copy discards the partial snapshot',
    () async {
      var active = true;
      Stream<Uint8List> content() async* {
        yield Uint8List(100);
        active = false;
        yield Uint8List(100);
      }

      await expectLater(
        native.withPickedFile<void>(
          PickedDocumentFixture(content()),
          snapshot: true,
          current: () => active,
          local: (_) async => fail('Partial file cannot be reviewed'),
          bytes: (_, _) async => fail('No upload'),
        ),
        throwsA(isA<web.DocumentReadCancelled>()),
      );
      expect(await root.list().isEmpty, isTrue);
    },
  );

  test(
    'an evicted snapshot directory cannot replace an applied result',
    () async {
      final result = await native.withPickedFile<bool>(
        PickedDocumentFixture(Stream.value(Uint8List(4))),
        snapshot: true,
        local: (path) async {
          final temp = File(path).parent;
          expect(temp.parent.path, root.path);
          await temp.delete(recursive: true);
          return true;
        },
        bytes: (_, _) async => fail('Unexpected upload'),
      );
      expect(result, isTrue);
      expect(await root.list().isEmpty, isTrue);
    },
  );

  test('declining a complete local snapshot removes it after review', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    final result = await native.withPickedFile<bool>(
      PickedDocumentFixture(Stream.value(bytes)),
      snapshot: true,
      local: (path) async {
        expect(await File(path).readAsBytes(), bytes);
        return false;
      },
      bytes: (_, _) async => fail('Unexpected upload'),
    );
    expect(result, isFalse);
    expect(await root.list().isEmpty, isTrue);
  });

  for (final (source, suffix) in [
    ('Omnira.NRB', 'snapshot.nrb'),
    ('archive.backup', 'snapshot.backup'),
    ('book.pb.gz', 'snapshot.backup'),
    ('older.zip', 'snapshot.backup'),
  ]) {
    test(
      'review of $source keeps its format without trusting the supplied path',
      () async {
        final result = await native.withPickedFile<bool>(
          PickedDocumentFixture(Stream.value(Uint8List(1)), name: '../$source'),
          snapshot: true,
          local: (path) async {
            expect(File(path).uri.pathSegments.last, suffix);
            return false;
          },
          bytes: (_, _) async => fail('Unexpected upload'),
        );
        expect(result, isFalse);
        expect(await root.list().isEmpty, isTrue);
      },
    );
  }

  group('Android private review', () {
    const documents = MethodChannel('dev.omnira.app/reader_photo');
    const snapshot = '/private/review.nrb';
    late List<String> calls;

    Future<bool?> review(Future<bool> Function(String) local) =>
        pickLibraryDocument<bool>(
          backup: true,
          local: local,
          bytes: (_, _) async => fail('Unexpected upload'),
        );

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      calls = [];
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(documents, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test(
      'a cancelled or oversized pick has no approval or cleanup request',
      () async {
        messenger.setMockMethodCallHandler(documents, (call) async {
          calls.add(call.method);
          expect(call.arguments, isNull);
          if (calls.length == 1) return null;
          throw PlatformException(code: 'restore.limit', message: 'private');
        });
        expect(await review((_) async => fail('cancelled')), isNull);
        await expectLater(
          review((_) async => fail('large')),
          throwsA(same(RestoreIssue.limit)),
        );
        expect(calls, ['pickBackup', 'pickBackup']);
      },
    );

    test('a cancelled picker releases only its own late snapshot', () async {
      final started = Completer<void>();
      final first = Completer<String?>();
      final reviewing = Completer<void>();
      final finish = Completer<bool>();
      var active = true;
      messenger.setMockMethodCallHandler(documents, (call) async {
        calls.add('${call.method} ${call.arguments}');
        if (call.method != 'pickBackup') return null;
        if (call.arguments == 'old') {
          started.complete();
          return first.future;
        }
        return snapshot;
      });

      Future<bool?> pick(String id) => pickLibraryDocument<bool>(
        backup: true,
        operationId: id,
        current: () => id == 'fresh' || active,
        local: (path) {
          expect(id, 'fresh');
          expect(path, snapshot);
          reviewing.complete();
          return finish.future;
        },
        bytes: (_, _) async => fail('Unexpected upload'),
      );

      final old = pick('old');
      await started.future;
      active = false;
      await cancelBackupSelection('old');
      expect(await pick('stopped'), isNull);
      final fresh = pick('fresh');
      await reviewing.future;
      first.complete('/private/old.nrb');
      expect(await old, isNull);
      expect(calls, [
        'pickBackup old',
        'cancelBackup old',
        'pickBackup fresh',
        'releaseBackup /private/old.nrb',
      ]);
      finish.complete(true);
      expect(await fresh, isTrue);
      expect(calls.last, 'releaseBackup $snapshot');
      expect(calls, hasLength(5));
    });

    test(
      'approval owns one native copy through decline, stale review and retry',
      () async {
        messenger.setMockMethodCallHandler(documents, (call) async {
          calls.add(call.method);
          if (call.method == 'pickBackup') {
            expect(call.arguments, isNull);
            return snapshot;
          }
          expect(call.method, 'releaseBackup');
          expect(call.arguments, snapshot);
          return null;
        });
        for (final decision in [false, null, true]) {
          final outcome = review((path) async {
            calls.add('review');
            expect(path, snapshot);
            if (decision == null) throw RestoreIssue.stale;
            return decision;
          });
          if (decision == null) {
            await expectLater(outcome, throwsA(same(RestoreIssue.stale)));
          } else {
            expect(await outcome, decision);
          }
        }
        expect(calls, [
          for (var i = 0; i < 3; i++) ...[
            'pickBackup',
            'review',
            'releaseBackup',
          ],
        ]);
      },
    );

    test('activity teardown cannot turn an approved merge into an apparent failure', () async {
      messenger.setMockMethodCallHandler(documents, (call) async {
        calls.add(call.method);
        if (call.method == 'pickBackup') return snapshot;
        throw MissingPluginException();
      });
      expect(await review((_) async => true), isTrue);
      expect(calls, ['pickBackup', 'releaseBackup']);
    });
  });
}
