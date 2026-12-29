part of 'video_recovery_test.dart';

Future<void> _approveBackup(WidgetTester tester, PlaybackEdition row) async {
  final s = tester.element(find.byType(VideoPlayerPage)).l10n;
  await _tap(tester, find.byTooltip(s.videoRemoteControls));
  await _tap(tester, find.text(s.videoFallback));
  await _tap(tester, find.text(row.label));
  expect(find.text(s.videoFallbackConsent(row.host)), findsOneWidget);
  await _tap(tester, find.text(s.videoFallback).last);
}

void _fallbackCases() {
  final current = _choice('Original', 'original.example.org');
  final low = _choice('Low', 'edge.example.org', lookup: true);
  final high = _choice('High', 'edge.example.org', lookup: true);
  final other = _choice('Other', 'other.example.org');

  testWidgets(
    'an approved play sequence excludes stale, repeated and unrelated renditions',
    (tester) async {
      final opened = <String>[];
      final stale = _choice('Old', 'old.example.org', expired: true);
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Film',
          edition: current,
          editions: [current, low, high, stale],
          approvedBackups: [current, other, stale, low, low, high],
          lease: PlaybackLease('initial', () async {}),
          previewEdition: (choice, {bool refresh = false}) async => choice,
          switchEdition: (choice) async {
            opened.add(choice.id);
            throw const PlaybackFailure(PlaybackIssue.unavailable, null);
          },
        ),
        (_) {},
      );
      expect(opened, isEmpty);
      surface.onStatus(0);
      surface.onText('failure:0');
      await _settle(tester);
      expect(opened, [low.id, high.id]);
      surface.onText('failure:0');
      await _settle(tester);
      expect(opened, [low.id, high.id]);
    },
  );

  testWidgets(
    'transport and decoder failures consume backups once in approval order',
    (tester) async {
      final previews = <String>[], opened = <String>[], closed = <String>[];
      final swaps = <int>[];
      final refreshes = <bool>[];
      final requests = <Map<String, dynamic>>[];
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: current,
          editions: [current, low, high, other],
          lease: PlaybackLease('initial', () async => closed.add(current.id)),
          previewEdition: (choice, {bool refresh = false}) async {
            refreshes.add(refresh);
            previews.add(choice.id);
            return choice;
          },
          switchEdition: (choice) async {
            opened.add(choice.id);
            if (choice == high) {
              throw const PlaybackFailure(PlaybackIssue.unavailable, null);
            }
            return PlaybackLease(choice.id, () async => closed.add(choice.id));
          },
        ),
        (message) {
          if (message['action'] != 'quality') return;
          final payload = message['value'] as Map<String, dynamic>;
          requests.add(payload);
          swaps.add(payload['sequence'] as int);
        },
      );
      for (final row in [high, low, other]) {
        await _approveBackup(tester, row);
      }
      expect(opened, isEmpty);
      expect(previews, [high.id, low.id, other.id]);
      previews.clear();
      surface.onStatus(0);
      surface.onText('failure:0');
      await _settle(tester);
      expect(opened, [high.id, low.id]);
      expect(closed, isEmpty);
      surface.onStatus(-swaps.single);
      await _settle(tester);
      expect(closed, [low.id]);
      expect(opened, [high.id, low.id, other.id]);
      expect(swaps, hasLength(2));
      expect(refreshes, orderedEquals(List.filled(6, false)));
      for (final payload in requests) {
        expect(payload['fallback'], isTrue);
        expect(payload['previous'], 0);
        expect(payload['seekable'], isTrue);
        expect(payload['keepTrack'], isFalse);
      }
      surface.onStatus(swaps.first);
      surface.onStatus(swaps.last);
      await _settle(tester);
      expect(closed, [low.id, current.id]);
      surface.onText('failure:0');
      surface.onText('failure:${swaps.last}');
      await _settle(tester);
      expect(previews, opened);
      expect(opened, hasLength(3));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(closed, [low.id, current.id, other.id]);
    },
  );

  testWidgets('removed and replaced backups are skipped without a lookup', (
    tester,
  ) async {
    var choices = [current, low, high, other];
    final opened = <String>[], previews = <String>[];
    final surface = await _attach(
      tester,
      VideoPlayerPage.source(
        title: 'Episode',
        edition: current,
        editions: choices,
        episodeOptions: (choices: () => choices, refresh: null),
        lease: PlaybackLease('initial', () async {}),
        previewEdition: (choice, {bool refresh = false}) async {
          previews.add(choice.id);
          return choice;
        },
        switchEdition: (choice) async {
          opened.add(choice.id);
          throw const PlaybackFailure(PlaybackIssue.unavailable, null);
        },
      ),
      (_) {},
    );
    await _approveBackup(tester, low);
    await _approveBackup(tester, high);
    final s = tester.element(find.byType(VideoPlayerPage)).l10n;
    await _tap(tester, find.byTooltip(s.videoRemoteControls));
    await _tap(tester, find.text(s.videoFallback));
    await _tap(tester, find.byTooltip(s.videoStopFallback).first);
    await _approveBackup(tester, other);
    previews.clear();
    choices = [current, low, _choice(high.id, 'changed.example.org'), other];
    surface.onStatus(0);
    await _settle(tester);
    expect(previews, [other.id]);
    expect(opened, [other.id]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a permission refusal ends automatic server selection', (
    tester,
  ) async {
    final previews = <String>[];
    final surface = await _attach(
      tester,
      VideoPlayerPage.source(
        title: 'Episode',
        edition: current,
        editions: [current, low, high],
        lease: PlaybackLease('initial', () async {}),
        previewEdition: (choice, {bool refresh = false}) async {
          previews.add(choice.id);
          return choice;
        },
        switchEdition: (_) async {
          throw const PlaybackFailure(PlaybackIssue.permission, 'sensitive');
        },
      ),
      (_) {},
    );
    await _approveBackup(tester, low);
    await _approveBackup(tester, high);
    previews.clear();
    surface.onStatus(0);
    await _settle(tester);
    surface.onStatus(0);
    await _settle(tester);
    expect(previews, [low.id]);
    expect(find.textContaining('sensitive'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'five approvals disable further additions until a row is removed',
    (tester) async {
      tester.view.physicalSize = const Size(960, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rows = [
        for (var i = 0; i < 6; i++) _choice('Server $i', 'host$i.example.org'),
      ];
      final previews = <String>[];
      await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: current,
          editions: [current, ...rows],
          lease: PlaybackLease('initial', () async {}),
          previewEdition: (choice, {bool refresh = false}) async {
            previews.add(choice.id);
            return choice;
          },
          switchEdition: (_) async => fail('No failure occurred'),
        ),
        (_) {},
      );
      for (final row in rows.take(5)) {
        await _approveBackup(tester, row);
      }
      final s = tester.element(find.byType(VideoPlayerPage)).l10n;
      await _tap(tester, find.byTooltip(s.videoRemoteControls));
      await _tap(tester, find.text(s.videoFallback));
      expect(find.text(s.videoFallbackLimit(5)), findsOneWidget);
      expect(find.byTooltip(s.videoStopFallback), findsNWidgets(5));
      await _tap(tester, find.text(rows.last.label));
      expect(previews, hasLength(5));
      await _tap(tester, find.byTooltip(s.videoStopFallback).first);
      await _approveBackup(tester, rows.last);
      expect(previews, rows.map((row) => row.id));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'backgrounding during fallback revokes the pending lease and queue',
    (tester) async {
      final opened = <String>[], closed = <String>[];
      final pending = Completer<PlaybackLease>();
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: current,
          editions: [current, low, high],
          lease: PlaybackLease('initial', () async => closed.add(current.id)),
          previewEdition: (choice, {bool refresh = false}) async => choice,
          switchEdition: (choice) {
            opened.add(choice.id);
            return pending.future;
          },
        ),
        (message) => expect(message['action'], isNot('quality')),
      );
      await _approveBackup(tester, low);
      await _approveBackup(tester, high);
      surface.onStatus(0);
      await _settle(tester);
      expect(opened, [low.id]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      pending.complete(PlaybackLease('late', () async => closed.add(low.id)));
      await _settle(tester);
      surface.onStatus(0);
      await _settle(tester);
      expect(closed, [low.id]);
      expect(opened, [low.id]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
