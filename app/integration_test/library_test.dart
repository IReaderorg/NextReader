import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/native_folders.dart';
import 'package:nextreader/features/storage/domain/destination.dart'
    show BackupScheduleUnconfirmed;
import 'package:integration_test/integration_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart'
    show DownloadException, DownloadIssue;
import 'package:nextreader/features/library/domain/library.dart'
    show EpubExportOptions, RestoreIssue;
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/engine.dart' show ensureEngine;
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/library/data/category_rules_store.dart';
import 'package:nextreader/features/library/data/reviews_store.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';

import 'package:nextreader/features/reader/display.dart';
import 'package:nextreader/platform/display.dart';
import 'package:nextreader/features/security/data/device_auth.dart';
import 'package:nextreader/bridge/local_verifier.dart';

import '../test/support/shelf_case.dart';
import 'category_rule_cases.dart';
import 'cloud_cases.dart';
import 'community_service_cases.dart';
import 'diagnostic_cases.dart';
import 'health_cases.dart';
import 'preference_cases.dart';
import 'quote_cases.dart';
import 'review_cases.dart';
import 'shelf_query_cases.dart';
import 'source_comparison_cases.dart';
import 'speech_service_cases.dart';
import 'sync_config_cases.dart';
import 'tracking_service_cases.dart';
import 'reading_rule_cases.dart';
import 'plugin_cases.dart';
import 'probe_pixel.dart';
import 'reader_media_cases.dart';
import 'download_queue_cases.dart';
import 'statistics_cases.dart';
import 'translation_cases.dart';
import 'translation_service_cases.dart';
import 'vault_cases.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native default stores always use the engine', (_) async {
    final services = AppServices.create();
    addTearDown(services.dispose);
    expect(services.categoryRules, isA<EngineCategoryRulesStore>());
    expect(createQuoteStore(), isA<EngineQuoteStore>());
    expect(createReviewStore(), isA<EngineReviewStore>());
    expect(
      createSavedTranslationRepository(),
      isA<EngineSavedTranslationRepository>(),
    );
  });
  shelfQueryTests();
  sourceComparisonTests();
  speechServiceTests();
  syncConfigTests();
  trackingServiceTests();
  readingRuleTests();
  readerMediaTests();
  downloadQueueTests();
  cloudTests();
  communityServiceTests();
  diagnosticTests();
  categoryRuleTests();
  quoteTests();
  reviewTests();
  translationTests();
  translationServiceTests();
  healthTests();
  preferenceTests();
  vaultTests();
  statisticsTests();
  pluginTests();
  testWidgets(
    'local authentication availability can be checked without a system prompt',
    (tester) async {
      final supported = await const DeviceAuth().supported();
      expect(supported, isA<bool>());
    },
  );
  testWidgets(
    'the native cover renderer rejects markup and produces PNG thumbnails',
    (tester) async {
      await ensureEngine();
      final pixels = await api.coverThumbnail(bytes: probePixel());
      expect(pixels.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      await expectLater(
        api.coverThumbnail(bytes: utf8.encode('<html>')),
        throwsA(anything),
      );
    },
  );

  testWidgets(
    'native PIN hashing and verification work without saving a device credential',
    (tester) async {
      const hasher = RustLocalVerifier();
      final record = await hasher.create('4609');
      expect(await hasher.check('1234', record), isFalse);
      expect(await hasher.check('4609', record), isTrue);
    },
  );
  testWidgets(
    'a separate recovery fills only missing IReader text after review',
    (_) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-recovery-');
      addTearDown(() => dir.delete(recursive: true));
      final database = '${dir.path}/legacy.sqlite3';
      final library = NativeLibrary(database: database);
      addTearDown(library.releaseIdleConnections);
      // Independent protobuf records for the same bookmarked chapter.
      final metadata = base64Decode(
        'CiYIFRIFL2NvdmUaBkJlYWNvbnoTCgQvb25lEglGaXJzdCBkYXkoAQ==',
      );
      final complete = base64Decode(
        'CjQIFRIFL2NvdmUaBkJlYWNvbnohCgQvb25lEglGaXJzdCBkYXkoAVIMUml2ZXIgbGlnaHQu',
      );
      final path = File('${dir.path}/copy.pb');
      await path.writeAsBytes(complete);
      // Exercise the real checked native calls while keeping scheduling private
      // to this fixture, including on a Windows runner.
      const folders = MethodChannel('dev.nextreader.app/folders');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final previous = debugDefaultTargetPlatformOverride;
      var granted = true;
      var revocations = 0;
      messenger.setMockMethodCallHandler(folders, (call) async {
        expect(call.method, 'revokeBackups');
        revocations++;
        return granted;
      });
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await library.restoreBytes(
          'input.pb',
          metadata,
          (plan) async => plan.added == 1 && plan.unavailable == 1,
        );
        expect(revocations, 1);
        revocations = 0;
        final book = (await library.books()).single;
        final part = (await library.contents(book.id)).single;
        expect(part.available, isFalse);
        expect(part.bookmarked, isTrue);
        expect(
          await library.recoverLegacyPath(path.path, (plan) async {
            expect(plan, (books: 1, chapters: 1));
            return false;
          }),
          isNull,
        );
        expect(revocations, 0);
        granted = false;
        await expectLater(
          library.recoverLegacyPath(path.path, (_) async => true),
          throwsA(isA<BackupScheduleUnconfirmed>()),
        );
        expect(revocations, 1);
        expect((await library.contents(book.id)).single.available, isFalse);
        granted = true;
        await expectLater(
          library.recoverLegacyPath(path.path, (plan) async {
            await path.writeAsBytes(metadata);
            return true;
          }),
          throwsA(RestoreIssue.stale),
        );
        expect((await library.contents(book.id)).single.available, isFalse);
        expect(revocations, 2);
        final result = await library.recoverLegacyBytes(
          'input.pb',
          complete,
          (plan) async => plan == (books: 1, chapters: 1),
        );
        expect(result, (books: 1, chapters: 1));
        expect(revocations, 3);
        await library.releaseIdleConnections();
        final reopened = NativeLibrary(database: database);
        addTearDown(reopened.releaseIdleConnections);
        expect((await reopened.books()).single.id, book.id);
        expect((await reopened.contents(book.id)).single.bookmarked, isTrue);
        expect((await reopened.read(book.id, 0)).text, 'River light.');
        await path.writeAsBytes(complete);
        expect(
          await reopened.recoverLegacyPath(path.path, (plan) async {
            expect(plan, (books: 0, chapters: 0));
            return true;
          }),
          isNull,
        );
        expect(revocations, 3);
      } finally {
        debugDefaultTargetPlatformOverride = previous;
        messenger.setMockMethodCallHandler(folders, null);
      }
    },
  );

  testWidgets(
    'a published backup opens in a new database and never overwrites an existing file',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-backup-');
      addTearDown(() => dir.delete(recursive: true));
      final source = NativeLibrary(database: '${dir.path}/local.db');
      addTearDown(source.releaseIdleConnections);
      final file = File('${dir.path}/Morning.txt');
      await file.writeAsString('Morning\n\nLight across the river.');
      final book = await source.importPath(file.path);
      await source.bookmark(book.id, 0, true);
      final folders = NativeFolders.desktop(pickDirectory: () async => dir.uri);
      final grant = (await folders.pick())!;
      const name = 'NextReader-2026-12-18T000000000000.nrb';
      await folders.write(grant.id, name, source);
      await expectLater(
        folders.write(grant.id, name, source),
        throwsA(
          predicate<Object>((e) => e.toString().contains('backup.exists')),
        ),
      );
      final staged = await source.backupToFolder(
        directory: grant.id,
        name: name,
        stageForAndroid: true,
      );
      expect(staged, matches(RegExp(r'^\.nextreader-[0-9a-f]{32}\.tmp$')));
      final cache = File('${grant.id}/$staged');
      expect(
        await cache.readAsBytes(),
        await File('${grant.id}/$name').readAsBytes(),
      );
      await cache.delete();
      final reopened = NativeLibrary(database: '${dir.path}/restored.db');
      addTearDown(reopened.releaseIdleConnections);
      await reopened.restorePath(
        '${dir.path}/$name',
        (plan) async => plan.added == 1,
      );
      final restored = (await reopened.books()).single;
      expect((await reopened.contents(restored.id)).first.bookmarked, isTrue);
      expect(
        (await reopened.read(restored.id, 0)).text,
        contains('Light across'),
      );
      if (Platform.isAndroid) {
        final mobile = NativeFolders.android(temporary: () async => dir);
        await expectLater(
          mobile.write('file:///unsupported', name, source),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'type', 'folder'),
          ),
        );
        expect(
          await dir
              .list(recursive: true, followLinks: false)
              .where((item) => item.path.endsWith('.tmp'))
              .isEmpty,
          isTrue,
        );
        await expectLater(
          mobile.release('file:///unsupported'),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'type', 'folder'),
          ),
        );
        const display = MethodChannel('dev.nextreader.app/display');
        try {
          expect(
            await display.invokeMethod<bool>('volumeNavigation', true),
            isTrue,
          );
        } finally {
          await display.invokeMethod<bool>('volumeNavigation', false);
        }
      }
    },
  );
  testWidgets(
    'bulk shelf changes keep separate memberships and undo only once',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-bulk-');
      addTearDown(() => dir.delete(recursive: true));
      final library = NativeLibrary(database: '${dir.path}/shelf.sqlite3');
      addTearDown(library.releaseIdleConnections);
      for (final title in ['Seasons', 'Ocean']) {
        final file = File('${dir.path}/$title.txt');
        await file.writeAsString('$title\n\nFirst chapter of $title.');
        await library.importPath(file.path);
      }
      await verifyShelf(library, library);
    },
  );
  testWidgets('the platform accepts and releases display requests', (
    tester,
  ) async {
    try {
      expect(await DisplayRequest.keepScreenOn(true), isTrue);
      expect(await DeviceDisplay.secureScreen(true), isTrue);
      if (Platform.isAndroid) {
        expect(await DeviceDisplay.readerBrightness(42), isTrue);
        expect(await DeviceDisplay.readerBrightness(51), isFalse);
        expect(await DeviceDisplay.readerBrightness(null), isTrue);
        expect(await DeviceDisplay.readerBrightness(50), isTrue);
      } else {
        expect(await DeviceDisplay.readerBrightness(42), isFalse);
      }
    } finally {
      if (Platform.isAndroid) {
        expect(await DeviceDisplay.readerBrightness(null), isTrue);
      }
      expect(await DeviceDisplay.secureScreen(false), isTrue);
      expect(await DisplayRequest.keepScreenOn(false), isTrue);
    }
  });
  testWidgets(
    'switching source retains a readable unmatched chapter, allows undo, and rejects stale workers',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp(
        'nextreader-source-switch-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final library = NativeLibrary(database: '${dir.path}/library.sqlite3');
      addTearDown(library.releaseIdleConnections);
      final old = Uri.parse('https://old.example.org/light/');
      final fresh = Uri.parse('https://new.example.org/fresh/');
      final original = (
        book: (title: 'Light', author: 'E.', url: old),
        genres: null,
        publicationStatus: 1,
        summary: 'Original',
        chapters: [
          for (final title in ['Autumn', 'Rain'])
            (title: title, uploadedAtMs: null, url: old.resolve(title)),
        ],
      );
      final target = (
        book: (title: 'New Light', author: 'E.', url: fresh),
        genres: null,
        publicationStatus: 2,
        summary: 'Updated',
        chapters: [
          for (final title in ['Rain', 'Summer'])
            (title: title, uploadedAtMs: null, url: fresh.resolve(title)),
        ],
      );
      final book = await library.linkSource('old', original);
      final id = book.id;
      final current = (await library.linkedBook(id))!;
      await library.storeLinked(
        id,
        current.revision,
        0,
        old.resolve('Autumn'),
        'Old text.',
      );
      await library.bookmark(id, 0, true);
      final plan = await library.previewMove(id, 'fresh', target, {});
      expect(plan.matched, 1);
      expect(plan.unmatched, 1);
      expect(plan.append, [1]);
      expect((await library.migrationOrigin(id))!.sourceId, 'old');
      await library.applyMove(id, 'fresh', target, {}, plan.token);
      final moved = (await library.linkedBook(id))!;
      expect(moved.sourceId, 'fresh');
      expect(moved.details.publicationStatus, 2);
      final metadata = (await library.shelfPage([id])).single;
      expect(metadata.isLocal, isFalse);
      expect(metadata.sourceId, 'fresh');
      expect(metadata.publicationStatus, 2);
      expect(metadata.lastUpdated, greaterThan(0));
      expect(metadata.fetchedAt, greaterThan(0));
      expect(moved.revision, greaterThan(current.revision));
      expect(moved.byIndex.keys, [1, 2]);
      expect(moved.byIndex[1]!.url, fresh.resolve('Rain'));
      expect((await library.read(id, 0)).text, 'Old text.');
      expect((await library.contents(id)).first.bookmarked, isTrue);
      await expectLater(
        library.storeLinked(
          id,
          current.revision,
          0,
          old.resolve('Autumn'),
          'Delayed',
        ),
        throwsA(anything),
      );
      expect((await library.migrationOrigin(id))!.canUndo, isTrue);
      await library.undoMove(id, moved.revision);
      expect((await library.linkedBook(id))!.sourceId, 'old');
      expect((await library.shelfPage([id])).single.publicationStatus, 1);
      expect((await library.read(id, 0)).text, 'Old text.');
    },
  );
  testWidgets(
    'highlights anchor to original UTF-16 ranges and flags change atomically',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-notes-');
      addTearDown(() => dir.delete(recursive: true));
      final db = '${dir.path}/library.sqlite3';
      final repo = NativeLibrary(database: db);
      addTearDown(repo.releaseIdleConnections);
      const text = '🌿 Bright rain. Light rain.';
      final book = await repo.saveBook('Tea', 'Wise', [
        (title: 'Leaves', text: text),
        (title: 'Seeds', text: 'Rain.'),
      ]);
      final first = text.indexOf('rain');
      final note = await repo.annotate(
        book.id,
        0,
        first,
        first + 4,
        'rain',
        'A day',
        2,
      );
      expect(note.quote, 'rain');
      expect(note.status, isNull);
      final reopened = NativeLibrary(database: db);
      final edited = await reopened.editNote(note, 'Rainy day', 1);
      expect(edited.revision, greaterThan(note.revision));
      await expectLater(reopened.deleteNote(note), throwsA(anything));
      expect((await reopened.notes(book.id)).single.note, 'Rainy day');
      final results = await reopened.searchText(book.id, 'RAIN', limit: 2);
      expect(results.hits.first.start, first);
      expect(results.hits, hasLength(2));
      final more = await reopened.searchText(
        book.id,
        'RAIN',
        from: results.next!,
      );
      expect(more.hits.single.index, 1);
      await reopened.changeChapters(
        book.id,
        [0, 1],
        read: true,
        bookmarked: true,
      );
      await expectLater(
        reopened.changeChapters(
          book.id,
          [0, 7],
          read: false,
          bookmarked: false,
        ),
        throwsA(anything),
      );
      expect(
        (await reopened.contents(book.id))
            .every((c) => c.wasRead && c.bookmarked),
        isTrue,
      );
      await reopened.deleteNote(edited);
      expect(await reopened.notes(book.id), isEmpty);
    },
  );
  testWidgets(
    'formatted EPUB reopens with the same chapter text and a linked index',
    (_) async {
      final dir = await Directory.systemTemp.createTemp('reader-export-');
      addTearDown(() => dir.delete(recursive: true));
      final library = NativeLibrary(database: '${dir.path}/library.sqlite3');
      addTearDown(library.releaseIdleConnections);
      final book = await library.saveBook('Sail', 'River', [
        (title: 'One', text: 'Ferry.'),
        (title: 'Moon', text: 'Water.'),
      ]);
      final bytes = await library.epubBytes(
        book.id,
        const EpubExportOptions(
          includeCover: false,
          includeToc: true,
          numberedChapters: true,
          relaxedSpacing: true,
        ),
      );
      final path = File('${dir.path}/copy.epub');
      await path.writeAsBytes(bytes);
      final restored = await library.importPath(path.path);
      expect(restored.count, 2);
      expect((await library.contents(restored.id)).last.title, '2. Moon');
      expect((await library.read(restored.id, 1)).text, 'Water.');
      expect((await library.contents(book.id)).last.title, 'Moon');
    },
  );

  testWidgets('native import survives reopening and removal of the original', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-test-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}/library.sqlite3';
    final library = NativeLibrary(database: db);
    addTearDown(library.releaseIdleConnections);
    final source = File('${dir.path}/Tide.txt');
    await source.writeAsString(
      'Chapter 1\nThe first tide.\nChapter 2\nThe second tide.',
    );
    expect(await library.books(), isEmpty);
    final book = await library.importPath(source.path);
    await source.delete();
    await library.position(book.id, 1, .5);
    await library.bookmark(book.id, 1, true);
    final reopened = NativeLibrary(database: db);
    expect((await reopened.books()).single.progress, .5);
    expect((await reopened.contents(book.id)).last.bookmarked, isTrue);
    expect((await reopened.read(book.id, 1)).text, 'The second tide.');
    final shelf = await reopened.createCollection('Train', bookId: book.id);
    expect(await reopened.members(shelf), {book.id});
    expect((await reopened.activity(history: true, offset: 0)).first.index, 1);
    final snapshot = File('${dir.path}/export.nrb');
    await snapshot.writeAsBytes(await reopened.backupBytes());
    final destination = NativeLibrary(database: '${dir.path}/recovered.sqlite');
    addTearDown(destination.releaseIdleConnections);
    expect(
      await destination.restorePath(snapshot.path, (report) async => false),
      isNull,
    );
    expect(await destination.books(), isEmpty);
    final result = await destination.restorePath(
      snapshot.path,
      (report) async => report.added == 1,
    );
    expect(result?.added, 1);
    expect((await destination.collections()).single.name, 'Train');
    final restored = (await destination.books()).single;
    expect(restored.progress, .5);
    expect((await destination.contents(restored.id)).last.bookmarked, isTrue);
  });

  testWidgets('source updates preserve previously downloaded chapters by URL', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-linked-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}/library.sqlite3';
    final native = NativeLibrary(database: db);
    addTearDown(native.releaseIdleConnections);
    final url = Uri.parse('https://fiction.example.org/river/');
    final book = (title: 'River', author: 'Author', url: url);
    final first = (
      title: 'Spring',
      uploadedAtMs: null,
      url: url.resolve('spring'),
    );
    final second = (
      title: 'Summer',
      uploadedAtMs: null,
      url: url.resolve('summer'),
    );
    final source = '-8910629616352283624';
    final saved = await native.linkSource(source, (
      book: book,
      genres: null,
      publicationStatus: 4,
      summary: 'Seasons',
      chapters: [first],
    ));
    expect(saved.downloaded, 0);
    await native.storeLinked(saved.id, 0, 0, first.url, 'Rain and clouds.');
    await native.position(saved.id, 0, 0.6);
    await native.bookmark(saved.id, 0, true);
    final reopened = NativeLibrary(database: db);
    final target = (await reopened.refreshTargets([saved.id])).single;
    expect(target.sourceId, source);
    expect(target.bookId, saved.id);
    expect(target.book, book);
    final update = (
      book: book,
      genres: null,
      publicationStatus: null,
      summary: 'Seasons',
      chapters: [second, first],
    );
    final result = await reopened.refreshLinked(
      saved.id,
      target.revision,
      source,
      update,
    );
    final refreshed = result.book;
    expect(result.added, 1);
    expect(
      (await reopened.refreshLinked(
        saved.id,
        target.revision,
        source,
        update,
      )).added,
      0,
    );
    expect(refreshed.id, saved.id);
    expect(await reopened.linkedIds(), [saved.id]);
    final linked = (await reopened.linkedBook(saved.id))!;
    expect(linked.sourceId, source);
    expect(linked.details.book, book);
    expect(linked.details.publicationStatus, 4);
    expect(linked.details.chapters, [first, second]);
    expect(refreshed.progress, 0.6);
    expect((await reopened.read(saved.id, 0)).text, 'Rain and clouds.');
    expect((await reopened.contents(saved.id)).last.available, isFalse);
    final health = await reopened.scanChapterHealth(saved.id);
    expect(health.scannedChapters, 1);
    expect(health.missingOffline, 1);
    final repair = health.repairs.single;
    expect(repair.index, 0);
    expect(repair.token, hasLength(64));
    final beforeRepair = await reopened.storagePreview(
      bookId: saved.id,
      onlyReadChapters: false,
    );
    expect(beforeRepair.chapters, 1);
    final queue = await api.downloadsRepair(
      db: db,
      bookId: saved.id,
      chapters: [repair.index],
      tokens: [repair.token],
    );
    expect(queue.jobs.single.total, 1);
    final protected = await reopened.storagePage();
    expect(protected.items.single.removable, 0);
    expect(protected.protectedChapters, 1);
    await expectLater(
      reopened.storageCleanup(beforeRepair),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.issue,
          'issue',
          DownloadIssue.stale,
        ),
      ),
    );
    expect((await reopened.read(saved.id, 0)).text, 'Rain and clouds.');
    expect(health.issues.single.title, first.title);
    final archive = File('${dir.path}/linked.nrb');
    await archive.writeAsBytes(await reopened.backupBytes());
    final restored = NativeLibrary(database: '${dir.path}/restored.sqlite3');
    addTearDown(restored.releaseIdleConnections);
    await restored.restorePath(archive.path, (plan) async => plan.added == 1);
    final id = (await restored.linkedIds()).single;
    expect((await restored.linkedBook(id))!.details.chapters, [first, second]);
    expect((await restored.read(id, 0)).text, 'Rain and clouds.');
    await restored.evictLinked(id, (await restored.linkedBook(id))!.revision, [
      first.url,
    ]);
    final evicted = (await restored.contents(id)).first;
    expect(evicted.available, isFalse);
    expect(evicted.bookmarked, isTrue);
    final unavailable = await restored.scanChapterHealth(id);
    expect(unavailable.missingOffline, 2);
    expect(unavailable.scannedChapters, 0);
    expect(unavailable.issues, isEmpty);
    expect((await restored.books()).single.progress, 0.6);
    final revision = (await restored.linkedBook(id))!.revision;
    await restored.storeLinked(id, revision, 0, first.url, 'Fresh copy.');
    final review = await restored.storagePreview(
      bookId: id,
      onlyReadChapters: false,
    );
    expect(review.chapters, 1);
    expect(await restored.storageCleanup(review), 1);
    expect((await restored.storagePage()).offline, 0);
    expect((await restored.contents(id)).first.bookmarked, isTrue);
    expect((await restored.books()).single.progress, 0.6);
    await restored.remove(id);
    expect(await restored.linkedIds(), isEmpty);
  });
}
