import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart'
    show MethodChannel, PlatformException, MissingPluginException;
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/picked_file.dart';
import 'package:nextreader/bridge/picked_file_io.dart' as native;
import 'package:nextreader/bridge/picked_file_upload.dart' as web;
import 'package:nextreader/features/library/domain/library.dart';

final class _Selection extends PlatformFile {
  _Selection(this.stream, {this.name = 'copy.pb'});
  final Stream<Uint8List> stream;

  @override
  final String name;
  @override
  Uri get uri => Uri.parse('content://fixture/copy');
  @override
  Never get xFile => fail('Unexpected file conversion');
  @override
  int? lengthSync() => null;
  @override
  Future<int?> length() async => null;
  @override
  Future<Uint8List> readAsBytes() async => fail('Unbounded read');
  @override
  Stream<Uint8List> readAsByteStream() => stream;
}

// Drain the large native test without storing 128 MiB. The small cases below
// exercise the actual snapshot, including cleanup after an interrupted stream.
class _DiscardFile extends Fake implements File {
  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _DiscardSink();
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
                _Selection(content()),
                snapshot: backup,
                local: (_) async => fail('No review'),
                bytes: (_, _) async => fail('No upload'),
              ),
              createFile: (_) => _DiscardFile(),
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
      'an interrupted stream retains its cause (browser $browser)',
      () async {
        const error = FormatException('fixture interrupted');
        Stream<Uint8List> content() async* {
          yield Uint8List(4);
          throw error;
        }

        await expectLater(
          pick(
            _Selection(content()),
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

  test('declining a complete local snapshot removes it after review', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    final result = await native.withPickedFile<bool>(
      _Selection(Stream.value(bytes)),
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
    ('NextReader.NRB', 'snapshot.nrb'),
    ('archive.backup', 'snapshot.backup'),
    ('book.pb.gz', 'snapshot.backup'),
    ('older.zip', 'snapshot.backup'),
  ]) {
    test(
      'review of $source keeps its format without trusting the supplied path',
      () async {
        final result = await native.withPickedFile<bool>(
          _Selection(Stream.value(Uint8List(1)), name: '../$source'),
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
    const documents = MethodChannel('dev.nextreader.app/reader_photo');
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
