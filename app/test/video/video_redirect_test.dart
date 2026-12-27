import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/source_video.dart';
import 'package:nextreader/features/video/presentation/video_redirect.dart';
import 'package:nextreader/l10n/app_strings.dart';

Future<BuildContext> _owner(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: const Scaffold(body: SizedBox.shrink()),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(Scaffold));
}

void main() {
  const first = 'https://media.example.test';
  const second = 'https://captions.example.test:8443';

  testWidgets('one review per failure, exact decisions and dismissal denies', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final owner = await _owner(tester);
    final s = owner.l10n;
    final review = VideoRedirectReview();
    final decisions = <(String, bool)>[];
    var reads = 0;
    final lease = PlaybackLease(
      'private-ticket',
      () async {},
      redirectOrigin: () async => ++reads == 1 ? first : second,
      redirectDecision: (origin, {required approved}) async {
        decisions.add((origin, approved));
      },
    );
    Future<bool?> failed() =>
        review.review(owner, lease, current: () => true, expiresAt: null);
    expect(reads, 0);
    final initial = failed();
    expect(await failed(), isFalse);
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(decisions, isEmpty);
    expect(find.text(s.videoRedirectConsent(first)), findsOneWidget);
    expect(find.textContaining(lease.address), findsNothing);
    await tester.tap(find.text(s.videoRedirectAllow));
    await tester.pumpAndSettle();
    expect(await initial, isTrue);
    expect(decisions, [(first, true)]);
    expect(reads, 1);

    final another = failed();
    await tester.pumpAndSettle();
    expect(find.text(s.videoRedirectConsent(second)), findsOneWidget);
    expect(decisions, [(first, true)]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await another, isFalse);
    expect(decisions, [(first, true), (second, false)]);
    expect(reads, 2);
  });

  testWidgets('stale lookup, cancelled dialog and late approval cannot retry', (
    tester,
  ) async {
    final owner = await _owner(tester);
    final s = owner.l10n;
    final review = VideoRedirectReview();
    final lookup = Completer<String?>();
    final handoff = Completer<void>();
    var decisions = 0;
    var active = true;
    final lease = PlaybackLease(
      'private-ticket',
      () async {},
      redirectOrigin: () => lookup.future,
      redirectDecision: (origin, {required approved}) async {
        decisions++;
        await handoff.future;
      },
    );
    Future<bool?> failed() =>
        review.review(owner, lease, current: () => active, expiresAt: null);
    final stale = failed();
    active = false;
    lookup.complete(first);
    await tester.pumpAndSettle();
    expect(await stale, isFalse);
    expect(find.byType(AlertDialog), findsNothing);

    active = true;
    final interrupted = failed();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    review.cancel();
    await tester.pumpAndSettle();
    expect(await interrupted, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    expect(decisions, 0);

    final late = failed();
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.videoRedirectAllow));
    await tester.pumpAndSettle();
    expect(decisions, 1);
    await lease.close();
    handoff.complete();
    await tester.pumpAndSettle();
    expect(await late, isFalse);
    expect(lease.canReviewRedirect, isFalse);
  });

  testWidgets(
    'no grant or private details on absent, expired or invalid offers',
    (tester) async {
      final owner = await _owner(tester);
      final review = VideoRedirectReview();
      final local = PlaybackLease('local', () async {});
      expect(local.canReviewRedirect, isFalse);
      var reads = 0;
      String? offer;
      final lease = PlaybackLease(
        'private-ticket',
        () async {},
        redirectOrigin: () async {
          reads++;
          return offer;
        },
        redirectDecision: (origin, {required approved}) async {
          fail('Unexpected decision');
        },
      );
      Future<bool?> request({DateTime? expiry, bool explicit = false}) =>
          review.review(
            owner,
            lease,
            current: () => true,
            expiresAt: expiry,
            explicit: explicit,
          );
      expect(await request(expiry: DateTime.utc(2000)), isFalse);
      expect(reads, 0);
      expect(await request(explicit: true), isNull);
      await tester.pumpAndSettle();
      expect(find.text(owner.l10n.videoRedirectNone), findsOneWidget);
      for (final invalid in [
        'http://invalid.test',
        '$first/private?hidden=1',
      ]) {
        offer = invalid;
        expect(await request(), isFalse);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('hidden'), findsNothing);
      }
      expect(reads, 3);
    },
  );
}
