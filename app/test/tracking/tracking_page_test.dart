import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/tracking/domain/manage_tracking.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';
import 'package:nextreader/features/tracking/presentation/tracking_page.dart';

import 'manage_tracking_test.dart' show FakeApi, Memory;

class FakeSignIn implements SignIn {
  @override
  Future<String?> authorize(Tracker tracker, String clientId) async => 'unused';
  @override
  Future<String> signInWithPassword(
    Tracker tracker, {
    required String username,
    required String password,
  }) async => 'kitsu-password-token';
  @override
  Future<String> refreshToken(
    Tracker tracker, {
    required String refreshToken,
    String? clientId,
  }) async => 'refreshed-oauth-token';
  @override
  Future<String> exchangeCode(
    Tracker tracker, {
    required String clientId,
    required String clientSecret,
    required String code,
    required String redirectUri,
  }) async => 'exchanged-anilist-token';
  @override
  String redirect(Tracker tracker) => 'https://example.invalid/';
  @override
  Future<void> register(Tracker tracker) async {}
  @override
  void cancel() {}
}

void main() {
  late FakeApi api;
  late ManageTracking manage;
  const book = TrackingBook(id: 7, title: 'Tide', chapter: 2, chapterCount: 10);
  setUp(() {
    api = FakeApi();
    manage = ManageTracking(Memory(), (provider, origin) => api);
  });
  Widget page({TrackingBook? selected, bool scale = false}) => MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale ? 2 : 1)),
      child: Directionality(
        textDirection: scale ? TextDirection.rtl : TextDirection.ltr,
        child: child!,
      ),
    ),
    home: TrackingPage(
      manage: manage,
      createSignIn: FakeSignIn.new,
      book: selected,
    ),
  );

  Future<void> tap(WidgetTester tester, String title) async {
    final target = find.text(title).last;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'account, search, link and send each need a separate user action',
    (tester) async {
      await tester.pumpWidget(page(selected: book));
      await tester.pumpAndSettle();
      expect(api.calls, isEmpty);
      await tap(tester, 'AniList');
      expect(api.calls, isEmpty);
      final secret = find.byKey(const Key('tracking-token'));
      expect(tester.widget<TextField>(secret).obscureText, isTrue);
      await tester.enterText(secret, 'fixture');
      await tap(tester, 'Connect');
      expect(api.calls, ['connect']);
      await tap(tester, 'AniList');
      expect(api.calls, ['connect']);
      await tap(tester, 'Search');
      expect(api.calls, ['connect', 'search']);
      await tap(tester, 'Tide');
      await tap(tester, 'Link title');
      expect(api.calls, ['connect', 'search', 'lookup']);
      await tap(tester, 'AniList');
      await tap(tester, 'Send update');
      expect(api.calls.where((s) => s.startsWith('push:')), isEmpty);
      await tap(tester, 'Send');
      expect(api.calls.last, 'push:2');
      expect(api.remote?.chapter, 2);
    },
  );

  testWidgets(
    'narrow RTL account controls work at 200 percent text without contacting a provider',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page(scale: true));
      await tester.pumpAndSettle();
      await tap(tester, 'AniList');
      expect(tester.takeException(), isNull);
      expect(api.calls, isEmpty);
    },
  );

  testWidgets(
    'Kitsu email/password sign-in and connected token refresh preserve links',
    (tester) async {
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();

      await tap(tester, 'Kitsu');
      await tap(tester, 'Sign in with Kitsu email & password');
      await tester.enterText(
        find.byKey(const Key('kitsu-username')),
        'reader@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('kitsu-password')),
        'secret-pass',
      );
      await tester.ensureVisible(find.byKey(const Key('kitsu-signin-btn')));
      await tester.tap(find.byKey(const Key('kitsu-signin-btn')));
      await tester.pumpAndSettle();
      expect(api.calls, ['connect']);

      // Reopen connected Kitsu account and refresh its OAuth token.
      await tap(tester, 'Kitsu');
      await tap(tester, 'Refresh OAuth token');
      await tester.enterText(
        find.byKey(const Key('manage-refresh-token')),
        'kitsu-refresh-123',
      );
      await tester.ensureVisible(find.byKey(const Key('manage-refresh-btn')));
      await tester.tap(find.byKey(const Key('manage-refresh-btn')));
      await tester.pumpAndSettle();
      expect(api.calls, ['connect', 'connect']);
    },
  );
}
