import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';
import 'package:nextreader/features/sources/data/wasm_backend_native.dart';
import 'package:nextreader/features/sources/domain/source.dart';

void diagnosticTests() {
  testWidgets(
    'repository installs check the declared source before downloading',
    (_) async {
      final folder = await Directory.systemTemp.createTemp('reader-source-id-');
      addTearDown(() => folder.delete(recursive: true));
      final backend = NativeWasmBackend(directory: folder.path);
      final entry = WasmRepoEntry(
        id: '../invalid',
        name: 'Invalid source',
        language: 'en',
        version: 1,
        abi: 1,
        adult: false,
        origins: const ['https://fixture.example.test'],
        coverOrigins: const [],
        wasmUrl: 'file:///not-an-install',
        sha256: '0' * 64,
      );
      await expectLater(
        backend.installFromRepo(
          entry,
          approvedOrigins: entry.origins,
          coverOrigins: entry.coverOrigins,
        ),
        throwsA(
          isA<SourceFailure>()
              .having((e) => e.issue, 'issue', SourceIssue.idMismatch)
              .having((e) => e.operation, 'operation', SourceOperation.install),
        ),
      );
      expect(await folder.list().isEmpty, isTrue);
    },
  );

  testWidgets(
    'diagnostics never create, migrate or expose a missing or damaged file',
    (_) async {
      final folder = await Directory.systemTemp.createTemp(
        'reader-diagnostics-',
      );
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/library.db');
      final library = NativeLibrary(database: file.path);
      addTearDown(library.releaseIdleConnections);
      Future<LibraryDiagnostics> check() =>
          library.libraryDiagnostics(checkIntegrity: true);
      final missing = await check();
      expect(missing.status, LibraryHealth.missing);
      expect(missing.runtime, isNull);
      expect(await file.exists(), isFalse);
      await file.writeAsString('not a database');
      final broken = await check();
      expect(broken.status, LibraryHealth.damaged);
      expect(broken.counts, isNull);
      expect(broken.runtime, isNull);
      expect(await file.readAsString(), 'not a database');
      final backend = NativeWasmBackend(directory: folder.path);
      await expectLater(
        backend.sourceDiagnostics('../private'),
        throwsA(
          isA<SourceFailure>()
              .having(
                (e) => e.operation,
                'operation',
                SourceOperation.diagnostics,
              )
              .having((e) => e.issue, 'issue', SourceIssue.invalidSource)
              .having(
                (e) => e.cause.toString(),
                'public cause',
                'diagnostics.invalidSource',
              )
              .having(
                (e) => e.toString(),
                'safe label',
                isNot(contains('private')),
              ),
        ),
      );
    },
  );
  testWidgets(
    'diagnostic counts and relational checks use the same local library',
    (_) async {
      final folder = await Directory.systemTemp.createTemp('reader-counts-');
      addTearDown(() => folder.delete(recursive: true));
      final library = NativeLibrary(database: '${folder.path}/library.db');
      addTearDown(library.releaseIdleConnections);
      await library.saveBook('A winter crossing', 'Ada', [
        (title: 'One', text: 'Ferry'),
        (title: 'Two', text: 'Light'),
      ]);
      final cache = await Directory('${folder.path}/wasm_sources/state')
          .create(recursive: true);
      await File('${cache.path}/fixture.test.http_cache.json')
          .writeAsString('cache');
      await File('${cache.path}/fixture.test.cookies.json')
          .writeAsString('ignored');
      // Check the native operation too. The UI intentionally tolerates an
      // unavailable runtime snapshot, which would mask its failure code here.
      final runtime = await api.runtimeDiagnostics(
        db: '${folder.path}/library.db',
      );
      expect(runtime.databaseBytes, greaterThan(0));
      final view = await library.libraryDiagnostics(checkIntegrity: false);
      expect(view.status, LibraryHealth.counted);
      expect(view.counts?.books, 1);
      expect(view.counts?.linkedBooks, 0);
      expect(view.counts?.chapters, 2);
      expect(view.counts?.downloadedChapters, 2);
      expect(view.counts?.unreadChapters, 2);
      expect(view.runtime?.databaseBytes, runtime.databaseBytes);
      expect(view.runtime?.walBytes, greaterThanOrEqualTo(0));
      expect(view.runtime?.sourceCacheFiles, 1);
      expect(view.runtime?.sourceCacheBytes, 5);
      expect(view.runtime?.sourceCacheTruncated, isFalse);
      expect(view.runtime?.queuedDownloads, 0);
      expect(view.runtime?.failedChapters, 0);
      expect(view.runtime?.runningTranslations, 0);
      expect(view.runtime?.translationsPaused, isFalse);
      await Directory('${cache.path}/invalid.test.http_cache.json').create();
      final checked = await library.libraryDiagnostics(checkIntegrity: true);
      expect(checked.status, LibraryHealth.healthy);
      expect(checked.counts, view.counts);
      expect(checked.schemaVersion, greaterThan(0));
      expect(checked.runtime?.sourceCacheFiles, 1);
      expect(checked.runtime?.sourceCacheBytes, 5);
      expect(checked.runtime?.sourceCacheTruncated, isTrue);
    },
  );
}
