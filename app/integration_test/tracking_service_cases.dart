import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/bridge/wire.dart' as wire;
import 'package:nextreader/features/tracking/data/tracking_store.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';
import 'package:nextreader/platform/secure_vault.dart';

void trackingServiceTests() {
  testWidgets(
    'native tracker migration preserves links, isolates books and rejects stale edits',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-tracking-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = '${directory.path}/library.db';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      final book = await library.saveBook('A local copy', 'Rae', [
        (title: 'One', text: 'First chapter'),
        (title: 'Two', text: 'Second chapter'),
      ]);
      if (!Platform.isWindows) {
        final alias = 'device.v1.${await api.deviceVaultSlot(db: db)}';
        addTearDown(
          () => PlatformVault('nextreader_cloud').replace(alias, null),
        );
      }

      EngineTrackingService open() => EngineTrackingService(database: db);
      final service = open();
      final rows = await service.accounts();
      expect(rows.map((row) => row.tracker), unorderedEquals(Tracker.values));
      expect(rows.any((row) => row.connected), isFalse);
      expect(
        await service.origin('https://READER.example.org:443/'),
        'https://reader.example.org',
      );
      await expectLater(
        service.origin('https://reader.example.org/hidden'),
        throwsA(
          isA<TrackingFailure>().having(
            (e) => e.issue,
            'issue',
            TrackIssue.rejected,
          ),
        ),
      );

      final legacy = jsonEncode({
        'provider': 'aniList',
        'token': 'synthetic-account-token-009',
        'id': '42',
        'name': 'Synthetic reader',
        'books': [
          {
            'book': book.id,
            'id': '6',
            'title': 'Tracked title',
            'total': 12,
            'auto': false,
            'reading': {'chapter': 1, 'status': 'reading', 'score': 5},
          },
        ],
      });
      Future<bool> migrate(String value) => api.trackingImport(
        db: db,
        tracker: wire.Tracker.aniList,
        legacy: value,
      );
      Future<TrackerInfo> account([int? id]) async =>
          (await open().accounts(bookId: id))
              .singleWhere((row) => row.tracker == Tracker.aniList);
      expect(await migrate('{'), isFalse);
      expect((await account()).unreadable, isTrue);
      expect(await migrate(legacy), isTrue);
      expect(await migrate(legacy), isTrue);
      final info = await account(book.id);
      expect(info.connected, isTrue);
      expect(info.count, 1);
      expect(info.link?.title.title, 'Tracked title');
      expect(info.link?.last?.score, 5);
      expect((await account()).link, isNull);
      expect((await account(book.id + 1)).link, isNull);
      await service.change(
        info,
        TrackingAction.automatic,
        bookId: book.id,
        enabled: true,
      );
      await service.record(
        bookId: book.id,
        chapter: 2,
        total: 2,
        incognito: true,
      );
      await expectLater(
        service.change(info, TrackingAction.unlink, bookId: book.id),
        throwsA(
          isA<TrackingFailure>().having(
            (e) => e.issue,
            'issue',
            TrackIssue.stale,
          ),
        ),
      );
      await library.releaseIdleConnections();
      final raw = latin1.decode(await File(db).readAsBytes());
      expect(raw.contains('synthetic-account-token-009'), isFalse);
      expect(raw.contains('Tracked title'), isFalse);
      final reopened = await account(book.id);
      expect(reopened.link?.automatic, isTrue);
      expect(reopened.link?.last?.chapter, 1);
      await service.change(reopened, TrackingAction.unlink, bookId: book.id);
      final unlinked = await account();
      expect(unlinked.count, 0);
      expect(unlinked.connected, isTrue);
      await service.change(unlinked, TrackingAction.disconnect);
      expect(await migrate(legacy), isTrue);
      expect((await account()).connected, isFalse);
      expect((await library.books()).single.id, book.id);
    },
  );
}
