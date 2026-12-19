import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/downloads/data/engine_downloads.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/library/domain/library.dart'
    show BackupNoticeKind;
import 'package:nextreader/features/sources/domain/source.dart' show Source;

void downloadQueueTests() {
  group('Durable download queue', () {
    late Directory root;
    late NativeLibrary library;
    late EngineDownloads queue;
    late int book;
    final url = Uri.parse('https://fiction.example.org/canal/');
    final first = (title: 'Lock', url: url.resolve('lock'));
    final second = (title: 'Tide', url: url.resolve('tide'));

    EngineDownloads store(NativeLibrary db) => EngineDownloads(
      database: db.database,
      sourceDirectory: '${root.path}/sources',
    );

    NativeLibrary open(String name) {
      final db = NativeLibrary(database: '${root.path}/$name.db');
      addTearDown(db.releaseIdleConnections);
      return db;
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('nextreader-queue-');
      addTearDown(() => root.delete(recursive: true));
      library = open('library');
      queue = store(library);
      book = (await library.linkSource('test.missing', (
        book: (title: 'The canal', author: 'Ada', url: url),
        summary: 'Test',
        chapters: [first, second],
      ))).id;
    });

    testWidgets(
      'preview rejects missing installations without changing the saved library',
      (_) async {
        final source = Source(
          id: 'test.missing',
          name: 'Missing',
          base: url,
          version: 1,
          language: 'en',
          sha256: 'a' * 64,
        );
        await expectLater(
          queue.coverPreview(source, url.resolve('art.png')),
          throwsA(
            isA<DownloadException>().having(
              (error) => error.issue,
              'issue',
              DownloadIssue.unavailable,
            ),
          ),
        );
        expect(await library.cover(book), isNull);
        expect((await queue.load()).jobs, isEmpty);
      },
    );

    testWidgets(
      'interactive saves checkpoint queued chapters and restore preserves only pending work',
      (_) async {
        final added = await queue.add(book, [1, 0, 0]);
        expect(added.jobs.single.total, 2);
        expect(await queue.poll(added.revision), isNull);
        await library.storeLinked(book, 0, 0, first.url, 'Opened at noon.');
        final updated = await queue.poll(added.revision);
        expect(updated?.jobs.single.completed, 1);
        final paused = await queue.control(DownloadAction.pause, bookId: book);
        expect(paused.jobs.single.state, DownloadState.paused);
        await library.releaseIdleConnections();
        expect((await store(library).load()).jobs.single.completed, 1);
        final archive = File('${root.path}/pending.nrb');
        await archive.writeAsBytes(await library.backupBytes());
        final restored = open('restored');
        await restored.restorePath(archive.path, (plan) async {
          expect(
            plan.warnings,
            contains((kind: BackupNoticeKind.downloads, count: 1)),
          );
          return true;
        });
        final pending = store(restored);
        final job = (await pending.load()).jobs.single;
        expect(job.state, DownloadState.paused);
        expect(job.total, 1);
        expect(job.completed, 0);
        expect((await restored.read(job.bookId, 0)).text, 'Opened at noon.');
        expect((await pending.exclude(job.bookId, [1])).jobs, isEmpty);
        await library.remove(book);
        expect((await queue.load()).jobs, isEmpty);
      },
    );

    testWidgets(
      'missing sources fail off the UI thread and survive reopening until cancelled',
      (_) async {
        await queue.add(book, [0]);
        await queue.work();
        final limit = Stopwatch()..start();
        var current = await queue.load();
        while (current.jobs.single.state == DownloadState.queued &&
            limit.elapsed < const Duration(seconds: 10)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          current = await queue.poll(current.revision) ?? current;
        }
        expect(current.jobs.single.state, DownloadState.failed);
        expect(current.jobs.single.failure, DownloadFailure.unavailable);
        expect(current.wakeAfterMs, isNull);
        expect((await library.contents(book)).first.available, isFalse);
        final next = store(library);
        expect(
          (await next.load()).jobs.single.failure,
          DownloadFailure.unavailable,
        );
        expect(
          (await next.control(DownloadAction.retryFailed)).jobs.single.state,
          DownloadState.queued,
        );
        expect((await next.control(DownloadAction.cancel)).jobs, isEmpty);
      },
    );
  });
}
