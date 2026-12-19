import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';
import 'package:nextreader/features/sources/data/wasm_backend_native.dart';
import 'package:nextreader/features/sources/domain/source.dart';

void diagnosticTests() {
  test(
    'repository installs check the declared source before downloading',
    () async {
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
          isA<SourceFailure>().having(
            (e) => e.message,
            'code',
            'source.id_mismatch',
          ),
        ),
      );
      expect(await folder.list().isEmpty, isTrue);
    },
  );

  test(
    'diagnostics never create, migrate or expose a missing or damaged file',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'reader-diagnostics-',
      );
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/library.db');
      final library = NativeLibrary(database: file.path);
      addTearDown(library.releaseIdleConnections);
      Future<LibraryDiagnostics> check() =>
          library.libraryDiagnostics(checkIntegrity: true);
      expect((await check()).status, LibraryHealth.missing);
      expect(await file.exists(), isFalse);
      await file.writeAsString('not a database');
      final broken = await check();
      expect(broken.status, LibraryHealth.damaged);
      expect(broken.counts, isNull);
      expect(await file.readAsString(), 'not a database');
      final backend = NativeWasmBackend(directory: folder.path);
      await expectLater(
        backend.sourceDiagnostics('../private'),
        throwsA(predicate((e) => e.toString() == 'diagnostics.invalidSource')),
      );
    },
  );
  test(
    'diagnostic counts and relational checks use the same local library',
    () async {
      final folder = await Directory.systemTemp.createTemp('reader-counts-');
      addTearDown(() => folder.delete(recursive: true));
      final library = NativeLibrary(database: '${folder.path}/library.db');
      addTearDown(library.releaseIdleConnections);
      await library.saveBook('A winter crossing', 'Ada', [
        (title: 'One', text: 'Ferry'),
        (title: 'Two', text: 'Light'),
      ]);
      final view = await library.libraryDiagnostics(checkIntegrity: false);
      expect(view.status, LibraryHealth.counted);
      expect(view.counts?.books, 1);
      expect(view.counts?.linkedBooks, 0);
      expect(view.counts?.chapters, 2);
      expect(view.counts?.downloadedChapters, 2);
      expect(view.counts?.unreadChapters, 2);
      final checked = await library.libraryDiagnostics(checkIntegrity: true);
      expect(checked.status, LibraryHealth.healthy);
      expect(checked.counts, view.counts);
      expect(checked.schemaVersion, greaterThan(0));
    },
  );
}
