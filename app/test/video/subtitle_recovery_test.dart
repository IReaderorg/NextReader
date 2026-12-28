import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_attachments.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/domain/subtitles.dart';
import 'package:omnira/features/video/presentation/subtitle_controls.dart';
import 'package:omnira/features/video/presentation/video_redirect.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
import 'package:omnira/l10n/app_strings.dart';

const _mirror = 'https://captions.example.test';
const _track = 'English (CC)';
const _local = [(startMs: 0, endMs: 1000, text: 'Local line')];
const _remote = [(startMs: 0, endMs: 1000, text: 'Source line')];

class _Decoder extends VideoControls {
  @override
  bool get ready => true;
  final installed = <List<SubtitleCue>>[];

  @override
  Future<void> append(
    List<SubtitleCue> cues, {
    bool first = true,
    bool last = true,
  }) async {
    if (last) installed.add(cues);
  }
}

class _Reader implements SubtitleReader {
  final attempts = <int>[];
  List<SubtitleCue>? result;
  int picks = 0;

  @override
  Future<List<SubtitleCue>> source(String ticket, int index) async {
    attempts.add(index);
    final rows = result;
    if (rows == null) throw StateError('private failure');
    return rows;
  }

  @override
  Future<List<SubtitleCue>> pick() async {
    picks++;
    return _local;
  }

  @override
  AttachmentRequest<SubtitleOptions> alternatives(String ticket) =>
      fail('Unexpected provider search');
  @override
  AttachmentRequest<List<SubtitleCue>> loadAlternative(
    String ticket,
    SubtitleOption choice, {
    required bool Function() approved,
  }) => fail('A retry cannot choose an alternative');
  @override
  Future<List<SubtitleCue>> embedded(List<String> chunks) =>
      fail('Unexpected embedded track');
  @override
  Future<Uint8List> storyboardFrame(String ticket, int positionMs) =>
      fail('Unexpected storyboard');
  @override
  Future<PlaybackTimeline> timeline(String ticket) =>
      fail('Unexpected timeline');
}

class _Session {
  final view = _Decoder();
  final reader = _Reader();
  final redirects = VideoRedirectReview();
  late final controls = SubtitleControls(view, reader);
  final decisions = <(String, bool)>[];
  String? pending;
  int lookups = 0;
  Completer<String?>? waiting;
  late final lease = PlaybackLease(
    'private-ticket',
    () async {},
    redirectOrigin: () async {
      lookups++;
      final response = waiting;
      return response == null ? pending : await response.future;
    },
    redirectDecision: (origin, {required approved}) async {
      expect(origin, pending);
      decisions.add((origin, approved));
      pending = null;
    },
  );

  Future<AppStrings> show(WidgetTester tester, {DateTime? expiry}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(const Size(320, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() {
      redirects.cancel();
      controls.dispose();
      view.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: SubtitlePanel(
            controls: controls,
            lease: lease,
            languages: const ['French', _track],
            transcript: const [],
            sourceExpiresAt: expiry,
            reviewRedirect: (owner, current) async =>
                await redirects.review(
                  owner,
                  lease,
                  current: current,
                  expiresAt: controls.reviewDeadline(expiry),
                ) ==
                true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(SubtitlePanel)).l10n;
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      230,
      scrollable: find
          .descendant(
            of: find.byType(SubtitlePanel),
            matching: find.byType(Scrollable),
          )
          .first,
    );
  }
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'approved redirect followed by a caption failure offers only same-track retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, s.videoCaptionFile);
      expect(session.controls.cues, _local);
      expect(session.lookups, 0);
      await _tap(tester, _track);
      expect(session.reader.attempts, [1]);
      expect(session.lookups, 1);
      expect(session.decisions, isEmpty);
      expect(find.text(s.videoRedirectReview), findsOneWidget);
      expect(find.text(s.retry), findsNothing);
      await _tap(tester, s.videoRedirectReview);
      expect(find.text(s.videoRedirectConsent(_mirror)), findsOneWidget);
      await _tap(tester, s.videoRedirectAllow);
      expect(session.decisions, [(_mirror, true)]);
      expect(session.reader.attempts, [1, 1]);
      expect(session.controls.cues, _local);
      expect(session.controls.visible, isTrue);
      expect(session.view.installed, [_local]);
      expect(find.text(s.videoLoadTrackFailure), findsOneWidget);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.videoRedirectNone), findsNothing);
      expect(find.textContaining('private'), findsNothing);
      session.reader.result = _remote;
      await _tap(tester, s.retry);
      expect(session.reader.attempts, [1, 1, 1]);
      expect(session.reader.picks, 1);
      expect(session.view.installed, [_local, _remote]);
      expect(find.text(s.videoLoadTrackFailure), findsNothing);
      expect(find.text(s.retry), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'withdrawn redirect is rechecked without a phantom dialog or an automatic retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, _track);
      session.pending = null;
      await _tap(tester, s.videoRedirectReview);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoRedirectNone), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      session.pending = _mirror;
      await _tap(tester, s.retry);
      expect(session.reader.attempts, [1, 1]);
      await _tap(tester, s.videoRedirectReview);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(session.decisions, [(_mirror, false)]);
      expect(session.reader.attempts, [1, 1]);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('an empty track retries without reviewing an unrelated offer', (
    tester,
  ) async {
    final session = _Session()..pending = _mirror;
    session.reader.result = const [];
    final s = await session.show(tester);
    await _tap(tester, _track);
    expect(session.lookups, 0);
    expect(find.text(s.videoRedirectReview), findsNothing);
    session.reader.result = _remote;
    await _tap(tester, s.retry);
    expect(session.reader.attempts, [1, 1]);
    expect(session.controls.cues, _remote);
    expect(session.decisions, isEmpty);
    expect(find.text(s.retry), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a pending status for a replaced track or closed sheet cannot return',
    (tester) async {
      for (final close in [false, true]) {
        final session = _Session()..waiting = Completer<String?>();
        final s = await session.show(tester);
        await _tap(tester, _track);
        expect(session.lookups, 1);
        if (close) {
          await tester.pumpWidget(const SizedBox.shrink());
        } else {
          await _tap(tester, s.videoCaptionFile);
          expect(session.controls.cues, _local);
        }
        session.waiting!.complete(_mirror);
        await tester.pumpAndSettle();
        expect(session.decisions, isEmpty);
        expect(session.reader.attempts, [1]);
        expect(find.text(s.videoRedirectReview), findsNothing);
        expect(find.text(s.retry), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'an invalid status cannot expose a path or retry a different quality',
    (tester) async {
      final session = _Session()..pending = '$_mirror/private/path';
      final s = await session.show(tester);
      await _tap(tester, _track);
      expect(find.textContaining('private'), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      final button = tester.widget<TextButton>(
        find.ancestor(
          of: find.text(s.retry),
          matching: find.byWidgetPredicate((widget) => widget is TextButton),
        ),
      );
      final oldRetry = button.onPressed!;
      session.controls.qualityChanged();
      await tester.pumpAndSettle();
      oldRetry();
      await tester.pumpAndSettle();
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      expect(find.text(s.videoLoadTrackFailure), findsNothing);
      expect(find.text(s.retry), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('expiry removes the offer without affecting a local pick', (
    tester,
  ) async {
    final session = _Session()..pending = _mirror;
    final s = await session.show(
      tester,
      expiry: DateTime.now().add(const Duration(seconds: 10)),
    );
    await _tap(tester, _track);
    expect(find.text(s.videoRedirectReview), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text(s.videoExpired), findsOneWidget);
    expect(find.text(s.videoRedirectReview), findsNothing);
    expect(find.text(s.retry), findsNothing);
    await _tap(tester, s.videoCaptionFile);
    expect(session.controls.cues, _local);
    expect(session.reader.attempts, [1]);
    expect(session.decisions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an offer expiring during confirmation closes it and allows retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, _track);
      expect(find.text(s.videoRedirectReview), findsOneWidget);
      await _tap(tester, s.videoRedirectReview);
      expect(find.text(s.videoRedirectConsent(_mirror)), findsOneWidget);
      await tester.pump(
        VideoRedirectReview.offerLifetime + const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      expect(session.lookups, 2);
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
