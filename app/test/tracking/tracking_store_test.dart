import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/data/tracking_store.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

import 'package:nextreader/platform/domain/secure_vault.dart';

class MemoryVault implements SecureVault {
  final secrets = <String, String>{};
  bool fail = false;
  int writes = 0;
  @override
  Future<String?> read(String key) async => secrets[key];
  @override
  Future<void> replace(String key, String? value) async {
    expect(++writes, 1);
    await Future<void>.delayed(Duration.zero);
    writes--;
    if (fail) throw const FormatException('private diagnostic');
    if (value == null) {
      secrets.remove(key);
    } else {
      secrets[key] = value;
    }
  }
}

void main() {
  const name = 'private display';
  const link = TrackingLink(
    TrackerTitle('6', 'Private book', chapters: 9),
    Reading(chapter: 3, status: ReadingStatus.hold, score: 5),
    automatic: true,
  );
  final state = TrackingState(
    const Account(token: 'fixture', name: name, id: '13'),
    {7: link},
  );
  late MemoryVault vault;
  late TrackingStore store;
  setUp(() {
    vault = MemoryVault();
    store = TrackingStore(vault);
  });

  test('round-trips an encrypted account and links as one private snapshot and removes them together', () async {
    await store.save(Tracker.aniList, state);
    expect(vault.secrets.keys.single, isNot(contains(name)));
    expect(vault.secrets.length, 1);
    final fresh = TrackingStore(vault);
    final actual = (await fresh.load(Tracker.aniList))!;
    expect(actual.account.token, 'fixture');
    expect(actual.link(7).title.title, 'Private book');
    expect(actual.link(7).automatic, isTrue);
    expect(actual.link(7).last?.score, 5);
    await fresh.save(Tracker.aniList, null);
    expect(vault.secrets, isEmpty);
  });
  test('serializes different provider saves and rejects unsupported private data without wiping it', () async {
    await Future.wait([
      store.save(Tracker.aniList, state),
      store.save(Tracker.kitsu, state),
    ]);
    expect(vault.secrets.length, 2);
    vault.secrets.updateAll((key, value) => 'not-json');
    await expectLater(store.load(Tracker.aniList), throwsA(TrackIssue.storage));
    expect(vault.secrets.values, everyElement('not-json'));
    vault.fail = true;
    await expectLater(
      store.save(Tracker.aniList, state),
      throwsA(TrackIssue.storage),
    );
    expect(vault.secrets.values, everyElement('not-json'));
  });
  test('never binds saved credentials to a different provider', () async {
    await store.save(Tracker.kitsu, state);
    await store.save(Tracker.aniList, state);
    vault.secrets[vault.secrets.keys.first] = vault.secrets.values.last;
    await expectLater(store.load(Tracker.kitsu), throwsA(TrackIssue.storage));
  });
}
