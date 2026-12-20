import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/bridge/engine.dart' show EngineDatabase;
import 'package:nextreader/features/reader/data/reader_backdrop_store.dart';
import 'package:nextreader/features/reader/domain/reader_backdrop.dart';
import 'package:nextreader/features/reader/presentation/reader_backdrop.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';
import 'backdrop_fixture.dart' show paperControl;

EngineDatabase _library() => EngineDatabase.withResolver(() async => 'library');
Future<bool> _approve() async => true;

TypeMatcher<BackdropFailure> _failure(
  BackdropOperation operation,
  BackdropIssue issue,
) => isA<BackdropFailure>()
    .having((error) => error.operation, 'operation', operation)
    .having((error) => error.issue, 'issue', issue);

Future<void> _openChoice(WidgetTester tester, ReaderBackdropStore store) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final settings = ReadingPreferences(null, backdrop: store);
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    localizedFeature(Scaffold(body: ReaderBackdropChoice(settings: settings))),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Android receives bounded bytes from the reader chooser and preserves cancellation and failures',
    (tester) async {
      const channel = MethodChannel('dev.nextreader.app/reader_photo');
      final messenger = tester.binding.defaultBinaryMessenger;
      Object? reply;
      var selections = 0, transfers = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pick');
        expect(call.arguments, isNull);
        selections++;
        if (reply case final PlatformException error) throw error;
        return reply;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = EngineReaderBackdropStore(
        database: _library(),
        prepare: ({required bytes}) async {
          transfers++;
          return bytes;
        },
      );
      expect(await store.pickAndPrepare(canPrepare: _approve), isNull);
      reply = Uint8List.fromList([7, 4]);
      expect(await store.pickAndPrepare(canPrepare: _approve), [7, 4]);
      reply = PlatformException(code: 'paper.limit');
      await expectLater(
        store.pickAndPrepare(canPrepare: _approve),
        throwsA(
          _failure(
            BackdropOperation.pick,
            BackdropIssue.tooLarge,
          ).having((error) => error.cause, 'cause', isA<PlatformException>()),
        ),
      );
      expect((selections, transfers), (3, 1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    skip: kIsWeb,
  );

  test(
    'cancelled, declined and revoked picks never transfer image bytes',
    () async {
      var reads = 0, approvals = 0, transfers = 0;
      Stream<List<int>>? selected;
      Stream<List<int>> source() async* {
        reads++;
        yield [1];
      }

      final store = EngineReaderBackdropStore(
        database: _library(),
        pick: () async => selected,
        prepare: ({required bytes}) async {
          transfers++;
          return bytes;
        },
      );
      Future<bool> decline() async {
        approvals++;
        return false;
      }

      expect(await store.pickAndPrepare(canPrepare: decline), isNull);
      expect(approvals, 0);
      selected = source();
      expect(await store.pickAndPrepare(canPrepare: decline), isNull);
      expect((approvals, reads), (1, 0));
      selected = source();
      expect(
        await store.pickAndPrepare(canPrepare: () async => ++approvals == 2),
        isNull,
      );
      expect((approvals, reads, transfers), (3, 1, 0));
    },
  );

  test('a different local origin cannot receive a pending photo or stored revision', () async {
    String? origin = 'http://localhost:4100';
    var calls = 0;
    final store = EngineReaderBackdropStore(
      origin: () => origin,
      database: EngineDatabase.withResolver(() async {
        calls++;
        return 'library';
      }),
      pick: () async {
        origin = 'http://localhost:4200';
        return Stream.value([1]);
      },
      prepare: ({required bytes}) async {
        calls++;
        return bytes;
      },
    );
    expect(store.access, BackdropAccess.localServer);
    await expectLater(
      store.pickAndPrepare(canPrepare: _approve),
      throwsA(_failure(BackdropOperation.pick, BackdropIssue.unavailable)),
    );
    expect(store.access, BackdropAccess.unavailable);
    await expectLater(
      store.revision(),
      throwsA(_failure(BackdropOperation.selection, BackdropIssue.unavailable)),
    );
    origin = null;
    await expectLater(
      store.remove('old'),
      throwsA(_failure(BackdropOperation.remove, BackdropIssue.unavailable)),
    );
    expect(calls, 0);
  });

  test(
    'a changed destination at the final consent check cannot receive bytes',
    () async {
      var origin = 'http://localhost:4100';
      var confirmations = 0, uploads = 0;
      final store = EngineReaderBackdropStore(
        origin: () => origin,
        database: _library(),
        pick: () async => Stream.value([1]),
        prepare: ({required bytes}) async {
          uploads++;
          return bytes;
        },
      );
      await expectLater(
        store.pickAndPrepare(
          canPrepare: () async {
            if (++confirmations == 2) origin = 'http://localhost:4200';
            return true;
          },
        ),
        throwsA(_failure(BackdropOperation.prepare, BackdropIssue.unavailable)),
      );
      expect(uploads, 0);
    },
  );

  test('the original stays separate from the exact approved preview', () async {
    final preview = Uint8List.fromList([7, 9]);
    final saved = <Uint8List>[];
    final store = EngineReaderBackdropStore(
      database: _library(),
      pick: () async => Stream.fromIterable([
        Uint8List(ReaderBackdropStore.maxBytes - 1),
        [3],
      ]),
      prepare: ({required bytes}) async {
        expect(bytes.length, ReaderBackdropStore.maxBytes);
        expect(bytes.last, 3);
        return preview;
      },
      replace: ({required db, expected, required bytes}) async {
        expect(db, 'library');
        expect(expected, isNull);
        saved.add(bytes);
        return 'fresh';
      },
    );
    final selected = await store.pickAndPrepare(canPrepare: _approve);
    expect(selected, same(preview));
    expect(saved, isEmpty);
    expect(await store.replace(null, selected!), 'fresh');
    expect(saved.single, same(preview));
  });

  test('empty and over-budget streams stop at the picker boundary', () async {
    var overflow = false, consumedTail = false, uploads = 0;
    Stream<List<int>> source() async* {
      if (!overflow) return;
      yield Uint8List(ReaderBackdropStore.maxBytes);
      yield [1];
      consumedTail = true;
    }

    final store = EngineReaderBackdropStore(
      database: _library(),
      pick: () async => source(),
      prepare: ({required bytes}) async {
        uploads++;
        return bytes;
      },
    );
    await expectLater(
      store.pickAndPrepare(canPrepare: _approve),
      throwsA(_failure(BackdropOperation.pick, BackdropIssue.invalidImage)),
    );
    overflow = true;
    await expectLater(
      store.pickAndPrepare(canPrepare: _approve),
      throwsA(_failure(BackdropOperation.pick, BackdropIssue.tooLarge)),
    );
    expect(consumedTail, isFalse);
    expect(uploads, 0);
  });

  test(
    'bounded replies and approved writes fail before rendering or publishing',
    () async {
      final oversized = Uint8List(ReaderBackdropStore.maxBytes + 1);
      var writes = 0;
      final store = EngineReaderBackdropStore(
        database: _library(),
        pick: () async => Stream.value([1]),
        prepare: ({required bytes}) async => oversized,
        read: ({required db, required expected}) async => Uint8List(0),
        replace: ({required db, expected, required bytes}) async {
          writes++;
          return 'fresh';
        },
      );
      await expectLater(
        store.pickAndPrepare(canPrepare: _approve),
        throwsA(_failure(BackdropOperation.prepare, BackdropIssue.tooLarge)),
      );
      await expectLater(
        store.read('old'),
        throwsA(_failure(BackdropOperation.read, BackdropIssue.invalidImage)),
      );
      await expectLater(
        store.replace('old', oversized),
        throwsA(_failure(BackdropOperation.replace, BackdropIssue.tooLarge)),
      );
      expect(writes, 0);
    },
  );

  test(
    'reads follow approved writes even after a stale deletion fails',
    () async {
      final started = Completer<void>();
      final publish = Completer<String>();
      final calls = <String>[];
      final store = EngineReaderBackdropStore(
        database: _library(),
        replace: ({required db, expected, required bytes}) async {
          calls.add('replace $expected');
          started.complete();
          return publish.future;
        },
        remove: ({required db, required expected}) async {
          calls.add('remove $expected');
          throw 'paper.stale';
        },
        selection: ({required db}) async {
          calls.add('revision');
          return 'new';
        },
        read: ({required db, required expected}) async {
          calls.add('read $expected');
          return Uint8List.fromList([4]);
        },
      );
      final writing = store.replace('old', Uint8List.fromList([4]));
      await started.future;
      final deletion = expectLater(
        store.remove('old'),
        throwsA(_failure(BackdropOperation.remove, BackdropIssue.conflict)),
      );
      final checking = store.revision();
      final reading = store.read('new');
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['replace old']);
      publish.complete('new');
      expect(await writing, 'new');
      await deletion;
      expect(await checking, 'new');
      expect(await reading, [4]);
      expect(calls, ['replace old', 'remove old', 'revision', 'read new']);
    },
  );

  test('engine failures retain their operation and cause without disclosing details', () async {
    for (final (cause, issue) in <(Object, BackdropIssue)>[
      ('paper.limit', BackdropIssue.tooLarge),
      ('paper.invalid', BackdropIssue.invalidImage),
      ('paper.damaged', BackdropIssue.invalidImage),
      ('paper.stale', BackdropIssue.conflict),
      ('paper.busy', BackdropIssue.failed),
      ('paper.storage', BackdropIssue.failed),
      ('paper.unavailable', BackdropIssue.unavailable),
      (StateError('private path or content'), BackdropIssue.failed),
    ]) {
      final store = EngineReaderBackdropStore(
        database: _library(),
        read: ({required db, required expected}) async => throw cause,
      );
      await expectLater(
        store.read('old'),
        throwsA(
          _failure(BackdropOperation.read, issue)
              .having((error) => error.cause, 'cause', same(cause))
              .having(
                (error) => error.toString(),
                'message',
                isNot(contains('private')),
              ),
        ),
      );
    }
  });

  testWidgets(
    'the server picker requires consent and damaged removal requires confirmation',
    (tester) async {
      var picks = 0;
      final removed = <String>[];
      final store = EngineReaderBackdropStore(
        origin: () => 'http://localhost:4100',
        database: _library(),
        selection: ({required db}) async => 'owned',
        pick: () async {
          picks++;
          return Stream.value([1]);
        },
        prepare: ({required bytes}) async => throw 'paper.limit',
        read: ({required db, required expected}) async => throw 'paper.damaged',
        remove: ({required db, required expected}) async =>
            removed.add(expected),
      );
      await _openChoice(tester, store);
      await tapVisible(tester, paperControl('choice'));
      expect(find.textContaining('servidor local'), findsOneWidget);
      expect(picks, 0);
      await tapVisible(tester, paperControl('approve'));
      expect(picks, 1);
      expect(find.textContaining('MiB'), findsOneWidget);
      await tapVisible(tester, paperControl('retry'));
      await tapVisible(tester, paperControl('remove'));
      expect(find.textContaining('No se puede mostrar'), findsOneWidget);
      expect(removed, isEmpty);
      await tapVisible(tester, paperControl('confirm-remove'));
      expect(removed, ['owned']);
    },
  );

  testWidgets(
    'a reply from an old origin never opens the preview or leaves it busy',
    (tester) async {
      String? origin = 'http://localhost:4100';
      final pending = Completer<Uint8List>();
      final store = EngineReaderBackdropStore(
        origin: () => origin,
        database: _library(),
        selection: ({required db}) async => null,
        pick: () async => Stream.value([1]),
        prepare: ({required bytes}) => pending.future,
      );
      await _openChoice(tester, store);
      await tapVisible(tester, paperControl('choice'));
      await tapVisible(tester, paperControl('approve'));
      origin = null;
      pending.complete(Uint8List.fromList([1]));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(paperControl('choice')).enabled, isFalse);
      expect(paperControl('preview'), findsNothing);
      expect(paperControl('apply'), findsNothing);
    },
  );
}
