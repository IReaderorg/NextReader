import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../fixtures.dart';

const _a = 'https://example.org/sources/index.json';
const _b = 'https://example.org/sources/other.json';
final _failure = throwsA(isA<SourceFailure>());

class _Store implements RepositoryStore {
  List<RepositoryPin> saved = [];
  bool fail = false;
  @override
  Future<List<RepositoryPin>> load() async => saved;
  @override
  Future<void> save(List<RepositoryPin> next) async {
    if (fail) throw const SourceFailure('Disk full');
    saved = List.of(next);
  }
}

void main() {
  late _Store store;
  late RepositoryDirectory directory;
  late List<String> calls;
  late Completer<SourceBatch> reply;
  late Uri origin;

  RepositoryDirectory create() => RepositoryDirectory(
    store,
    preview: (url) async {
      calls.add(url);
      return (batch: await reply.future, origin: origin);
    },
  );

  setUp(() async {
    store = _Store();
    calls = [];
    origin = Uri.parse(_a);
    reply = Completer<SourceBatch>();
    directory = create();
    await directory.load();
    await directory.save(' First ', _a);
    await directory.save('Second', _b);
  });

  test(
    'edits, reorders, toggles and restores pins without contacting publishers',
    () async {
      final first = directory.pins.first;
      expect(first.name, 'First');
      await directory.move(first, 1);
      await directory.save('Renamed', _a, previous: first);
      await directory.setEnabled(directory.pins.last, false);
      final restored = create();
      await restored.load();
      expect(restored.pins.map((e) => e.url.toString()), [_b, _a]);
      expect(restored.pins.last.name, 'Renamed');
      expect(restored.pins.last.enabled, isFalse);
      await expectLater(restored.refresh(restored.pins.last), _failure);
      await restored.remove(restored.pins.first);
      expect(store.saved.single.name, 'Renamed');
      expect(calls, isEmpty);
    },
  );

  test(
    'rejects ambiguous names, insecure links and duplicates before persistence',
    () async {
      for (final bad in [
        '{"id":"x"}',
        'http://example.org/index',
        'https://user@example.org/x',
        'https://example.org:9000/x',
        'https://127.0.0.1/x',
        'https://local.test.local/x',
        'https://example.org/x#hidden',
        'https://example.org/with space',
        _a,
      ]) {
        await expectLater(directory.save('Third', bad), _failure);
      }
      for (final bad in ['', ' \n ', 'a\u202Eorg', 'a' * 90]) {
        await expectLater(
          directory.save(bad, 'https://other.example.org/x'),
          _failure,
        );
      }
      await expectLater(
        directory.save('First', _b, previous: directory.pins.first),
        _failure,
      );
      expect(directory.pins, hasLength(2));
      expect(calls, isEmpty);
    },
  );

  test('publishes only committed writes, including refresh metadata', () async {
    final first = directory.pins.first;
    store.fail = true;
    await expectLater(directory.remove(first), _failure);
    reply.complete(decodeSources(sourceJson));
    await expectLater(directory.refresh(first), _failure);
    expect(directory.pins.first, same(first));
    expect(directory.pins.first.checkedAt, isNull);
    expect(calls, [_a]);
  });

  test('a refresh follows the same pin after reorder and rejects a repointed response', () async {
    final first = directory.pins.first;
    final request = directory.refresh(first);
    await expectLater(directory.refresh(first), _failure);
    await directory.move(first, 1);
    reply.complete(decodeSources(sourceJson));
    final report = await request;
    expect(directory.pins.last, same(report.pin));
    expect(report.pin.count, 1);
    expect(report.pin.checkedAt, isNotNull);
    expect(report.batch.sources.single.name, 'Online shelf');
    origin = Uri.parse(_b);
    await expectLater(directory.refresh(report.pin), _failure);
    expect(directory.pins.last, same(report.pin));
    await directory.save(
      'Changed',
      'https://other.example.org/x',
      previous: report.pin,
    );
    expect(directory.pins.last.checkedAt, isNull);
    expect(directory.pins.last.count, isNull);
  });

  for (final change in ['disable', 'edit', 'delete and re-add']) {
    test(
      'discards in-flight data on $change even if the URL is reused',
      () async {
        final first = directory.pins.first;
        final pending = directory.refresh(first);
        switch (change) {
          case 'disable':
            await directory.setEnabled(first, false);
          case 'edit':
            await directory.save(
              'New',
              'https://other.example.org/index',
              previous: first,
            );
          default:
            await directory.remove(first);
            await directory.save(first.name, _a);
        }
        reply.complete(decodeSources(sourceJson));
        await expectLater(pending, _failure);
        await expectLater(directory.refresh(first), _failure);
        expect(calls, [_a]);
        expect(directory.pins.every((p) => p.checkedAt == null), isTrue);
      },
    );
  }
}
