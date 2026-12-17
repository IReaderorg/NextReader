import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/domain/manage_tracking.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

class Memory implements TrackingRepository {
  final data = <Tracker, TrackingState>{};
  int reads = 0;
  Tracker? corrupt;
  @override
  Future<TrackingState?> load(Tracker tracker) async {
    reads++;
    if (corrupt == tracker) throw TrackIssue.storage;
    return data[tracker];
  }

  @override
  Future<void> save(Tracker tracker, TrackingState? value) async {
    if (value == null) {
      data.remove(tracker);
    } else {
      data[tracker] = value;
    }
  }
}

class FakeApi implements TrackerApi {
  final calls = <String>[];
  Reading? remote;
  TrackIssue? failure;
  @override
  Future<Account> connect(String token) async {
    calls.add('connect');
    return Account(token: token, name: 'Reader', id: '13');
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    calls.add('search');
    return [const TrackerTitle('12', 'Tide', chapters: 10)];
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    calls.add('lookup');
    if (failure case final issue?) throw issue;
    return remote == null ? null : RemoteEntry(remote!);
  }

  @override
  Future<void> push(
    Account account,
    String id,
    Reading reading,
    RemoteEntry? previous,
  ) async {
    calls.add('push:${reading.chapter}');
    remote = reading;
  }
}

void main() {
  const tracker = Tracker.aniList;
  late Memory store;
  late FakeApi api;
  late ManageTracking manage;
  setUp(() {
    store = Memory();
    api = FakeApi();
    manage = ManageTracking(store, (provider, origin) => api);
  });

  Future<void> link() async {
    await manage.connect(tracker, 'fixture');
    final title = (await manage.search(tracker, 'Tide')).single;
    await manage.link(tracker, 7, title);
  }

  test(
    'linking checks existing progress without publishing or opting in',
    () async {
      await link();
      expect(api.calls, ['connect', 'search', 'lookup']);
      expect((await manage.accounts(7))[tracker]?.link?.automatic, isFalse);
      expect(await manage.isTracked(7), isTrue);
      expect(await manage.isTracked(8), isFalse);
      api.calls.clear();
      await manage.record(7, 4, 10, incognito: false);
      expect(api.calls, isEmpty);
      await manage.unlink(tracker, 7);
      expect(await manage.isTracked(7), isFalse);
      expect(api.calls, isEmpty);
      await manage.disconnect(tracker);
      expect(store.data, isEmpty);
    },
  );
  test('incognito bypasses even local lookups and automatic changes require a linked remote entry', () async {
    await link();
    final reads = store.reads;
    await manage.record(7, 4, 10, incognito: true);
    expect(store.reads, reads);
    await expectLater(
      manage.automatic(tracker, 7, true),
      throwsA(TrackIssue.rejected),
    );
    await manage.send(
      tracker,
      7,
      const Reading(chapter: 1, status: ReadingStatus.reading, score: 7),
    );
    await manage.automatic(tracker, 7, true);
    api.calls.clear();
    await manage.record(7, 2, 10, incognito: true);
    await manage.record(7, 11, 10, incognito: false);
    await manage.record(8, 2, 10, incognito: false);
    expect(api.calls, isEmpty);
    await Future.wait([
      manage.record(7, 3, 10, incognito: false),
      manage.record(7, 2, 10, incognito: false),
    ]);
    expect(api.calls, ['lookup', 'push:3']);
    expect(api.remote?.score, isNull);
    expect((await manage.accounts(7))[tracker]?.link?.last?.score, 7);
    api.remote = const Reading(chapter: 6, status: ReadingStatus.reading);
    await manage.record(7, 4, 10, incognito: false);
    expect(api.remote?.chapter, 6);
    api.remote = const Reading(chapter: 6, status: ReadingStatus.hold);
    await manage.record(7, 7, 10, incognito: false);
    expect(api.remote?.status, ReadingStatus.hold);
  });

  test(
    'a remote change after linking is reported before a manual overwrite',
    () async {
      await link();
      api.remote = const Reading(chapter: 6, status: ReadingStatus.reading);
      await expectLater(
        manage.send(
          tracker,
          7,
          const Reading(chapter: 2, status: ReadingStatus.reading),
        ),
        throwsA(TrackIssue.conflict),
      );
      expect(api.calls.where((v) => v.startsWith('push:')), isEmpty);
      await manage.refresh(tracker, 7);
      expect((await manage.accounts(7))[tracker]?.link?.last?.chapter, 6);
    },
  );

  test('automatic errors never escape into chapter completion or create delayed writes', () async {
    api.remote = const Reading(chapter: 1, status: ReadingStatus.reading);
    await link();
    await manage.automatic(tracker, 7, true);
    api.failure = TrackIssue.credentials;
    await manage.record(7, 4, 10, incognito: false);
    expect((await manage.accounts(7))[tracker]?.issue, TrackIssue.credentials);
    await manage.disconnect(tracker);
    api.calls.clear();
    await manage.record(7, 6, 10, incognito: false);
    expect(api.calls, isEmpty);
  });
  test(
    'one unreadable account does not hide another or clear any stored link',
    () async {
      await link();
      store.corrupt = Tracker.kitsu;
      final accounts = await manage.accounts(7);
      expect(accounts[Tracker.kitsu]?.issue, TrackIssue.storage);
      expect(accounts[tracker]?.link?.title.title, 'Tide');
      expect(await manage.isTracked(7), isTrue);
      expect(store.data.keys, [tracker]);
      expect(api.calls, ['connect', 'search', 'lookup']);
    },
  );
}
