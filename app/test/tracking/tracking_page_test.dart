import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/tracking/data/authorization.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';
import 'package:nextreader/features/tracking/presentation/tracking_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'tracking_fixture.dart';

class _DelayedGrant extends TrackingFixture {
  final grant = Completer<TrackingAuthorization>();

  @override
  Future<TrackingAuthorization> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) {
    calls.add('authorize');
    return grant.future;
  }
}

class _FailedLoad extends TrackingFixture {
  bool first = true;
  @override
  Future<List<TrackerInfo>> accounts({int? bookId}) async {
    if (first) {
      first = false;
      throw const TrackingFailure(
        TrackIssue.storage,
        'accounts',
        'private path',
      );
    }
    return super.accounts(bookId: bookId);
  }
}

void main() {
  late TrackingFixture service;
  const book = TrackingBook(id: 7, title: 'Tide', chapter: 2, chapterCount: 10);
  setUp(() => service = TrackingFixture());

  Widget page({
    TrackingBook? selected,
    bool scale = false,
    String locale = 'en',
    Future<bool> Function(Uri)? open,
  }) => MaterialApp(
    locale: Locale(locale),
    localizationsDelegates: AppStrings.delegates,
    supportedLocales: AppStrings.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale ? 2 : 1)),
      child: child!,
    ),
    home: TrackingPage(
      service: service,
      createBrowser: () =>
          TrackerAuthorization(service, open: open ?? ((_) async => true)),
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

  Finder field(String key) => find.byKey(Key(key));

  void linked() {
    service.connected.add(Tracker.aniList);
    service.links[Tracker.aniList] = const TrackingLink(
      TrackingFixture.title,
      TrackingFixture.progress,
    );
  }

  testWidgets(
    'account, search, link and rollback each need a separate user action',
    (tester) async {
      await tester.pumpWidget(page(selected: book));
      await tester.pumpAndSettle();
      expect(service.lookups, [7]);
      await tap(tester, 'AniList');
      expect(service.calls, isEmpty);
      final token = field('tracking-token');
      expect(tester.widget<TextField>(token).obscureText, isTrue);
      await tester.enterText(token, 'fixture');
      await tap(tester, 'Connect');
      expect(service.calls, ['token']);
      await tap(tester, 'AniList');
      expect(service.calls, ['token']);
      await tap(tester, 'Search');
      expect(service.calls, ['token', 'search']);
      expect(service.query, 'Tide');
      await tap(tester, 'Tide');
      await tap(tester, 'Cancel');
      expect(service.calls, ['token', 'search']);
      await tap(tester, 'Tide');
      await tap(tester, 'Link title');
      expect(service.calls, ['token', 'search', 'link']);
      await tap(tester, 'AniList');
      await tap(tester, 'Send update');
      expect(find.text('Move progress back?'), findsOneWidget);
      expect(service.update, isNull);
      await tap(tester, 'Send');
      expect(service.calls.last, 'send');
      expect(service.update?.chapter, 2);
      expect(service.update?.score, isNull);
      expect(service.requested?.revision, 'v2');
    },
  );

  testWidgets(
    'narrow Arabic account controls work at 200 percent text without contacting a provider',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page(scale: true, locale: 'ar'));
      await tester.pumpAndSettle();
      await tap(tester, 'AniList');
      expect(find.text('ربط AniList'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byType(TrackingPage))),
        TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
      expect(service.calls, isEmpty);
    },
  );

  testWidgets(
    'Kitsu credentials preserve password whitespace and refresh uses the displayed revision',
    (tester) async {
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tap(tester, 'Kitsu');
      await tap(tester, 'Sign in with Kitsu email & password');
      await tester.enterText(field('kitsu-username'), 'reader@example.org');
      await tester.enterText(field('kitsu-password'), ' secret-pass ');
      await tap(tester, 'Sign in to Kitsu');
      expect(service.calls, ['kitsuPassword']);
      expect(service.username, 'reader@example.org');
      expect(service.secret, ' secret-pass ');
      await tap(tester, 'Kitsu');
      await tap(tester, 'Refresh OAuth token');
      await tester.enterText(field('manage-refresh-token'), 'kitsu-refresh');
      service.revision++;
      service.rejection = const TrackingFailure(TrackIssue.conflict, 'refresh');
      await tap(tester, 'Update access token');
      expect(service.calls, ['kitsuPassword', 'refresh']);
      expect(service.secret, 'kitsu-refresh');
      expect(service.replaceRevision, 'v1');
      expect(find.textContaining('The entry changed'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(field('manage-refresh-token'))
            .controller!
            .text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'private server approval shows the canonical origin and never sends on dismissal',
    (tester) async {
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tap(tester, 'MyNovelList');
      await tester.enterText(
        field('tracking-server'),
        'https://READER.example.org:443/',
      );
      await tester.enterText(field('tracking-token'), 'synthetic-token');
      await tap(tester, 'Connect');
      expect(service.server, 'https://READER.example.org:443/');
      expect(find.textContaining('https://reader.example.org'), findsOneWidget);
      await tap(tester, 'Cancel');
      expect(service.calls, isEmpty);
      await tap(tester, 'Connect');
      await tap(tester, 'Trust and connect');
      expect(service.calls, ['token']);
      expect(service.destination, 'https://reader.example.org');
      expect(service.secret, 'synthetic-token');
    },
  );

  testWidgets(
    'Spanish sign-in failures clear the secret and never show provider diagnostics',
    (tester) async {
      service.rejection = const TrackingFailure(
        TrackIssue.credentials,
        'connect',
        'private diagnostic',
      );
      await tester.pumpWidget(page(locale: 'es'));
      await tester.pumpAndSettle();
      await tap(tester, 'MangaUpdates');
      final token = field('tracking-token');
      await tester.enterText(token, 'manufactured-secret');
      final labels = tester.element(find.byType(TrackingPage)).l10n;
      await tap(tester, labels.connect);
      expect(find.textContaining('Error de autorización.'), findsOneWidget);
      expect(find.textContaining('private diagnostic'), findsNothing);
      expect(tester.widget<TextField>(token).controller!.text, isEmpty);
      expect(service.calls, ['token']);
    },
  );

  testWidgets(
    'capabilities restrict rating and status, automatic updates and unlink require consent',
    (tester) async {
      linked();
      service.scores = false;
      service.rereading = false;
      await tester.pumpWidget(page(selected: book));
      await tester.pumpAndSettle();
      await tap(tester, 'AniList');
      expect(find.text('Score'), findsNothing);
      final dropdown = tester.widget<DropdownButton<ReadingStatus>>(
        find.byType(DropdownButton<ReadingStatus>),
      );
      expect(
        dropdown.items!.map((i) => i.value),
        isNot(contains(ReadingStatus.repeating)),
      );
      await tap(tester, 'Automatic updates');
      await tap(tester, 'Cancel');
      expect(service.calls, isEmpty);
      await tap(tester, 'Automatic updates');
      await tap(tester, 'Enable');
      expect(service.enabled, isTrue);
      await tap(tester, 'AniList');
      await tap(tester, 'Refresh entry');
      // Refresh keeps this editor open with the newly read account revision.
      expect(service.calls, ['automatic', 'refresh']);
      final refreshed = 'v${service.revision}';
      expect(find.widgetWithText(TextButton, 'Unlink book'), findsOneWidget);
      await tap(tester, 'Unlink book');
      expect(service.links, contains(Tracker.aniList));
      await tap(tester, 'Unlink');
      expect(service.calls, ['automatic', 'refresh', 'unlink']);
      expect(service.requested?.revision, refreshed);
      expect(service.connected, contains(Tracker.aniList));
      expect(service.links, isEmpty);
    },
  );

  testWidgets('an unreadable provider requires confirmation before removal', (
    tester,
  ) async {
    service.unreadable = true;
    await tester.pumpWidget(page(selected: book));
    await tester.pumpAndSettle();
    expect(find.textContaining('saved account'), findsOneWidget);
    await tap(tester, 'AniList');
    expect(find.textContaining('saved account'), findsNWidgets(2));
    await tap(tester, 'Disconnect');
    expect(find.textContaining('entire local record'), findsOneWidget);
    expect(service.calls, isEmpty);
    await tap(tester, 'Disconnect');
    expect(service.requested?.revision, 'v0');
    expect(service.calls, ['disconnect']);
  });

  testWidgets(
    'a failed account load is recoverable without exposing a device path',
    (tester) async {
      service = _FailedLoad();
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.textContaining('Private storage'), findsOneWidget);
      expect(find.textContaining('private path'), findsNothing);
      await tap(tester, 'Retry');
      expect(find.text('Connect an account'), findsNWidgets(5));
    },
  );

  testWidgets(
    'a grant arriving during sheet dismissal never opens the browser',
    (tester) async {
      final delayed = _DelayedGrant();
      service = delayed;
      final opened = <Uri>[];
      await tester.pumpWidget(
        page(
          open: (uri) async {
            opened.add(uri);
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, 'MyAnimeList');
      await tap(tester, 'Sign in with your browser');
      await tester.enterText(field('tracker-client'), 'public');
      final start = find.text('Open MyAnimeList');
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pump();
      expect(service.calls, ['authorize']);
      Navigator.of(tester.element(start)).pop();
      delayed.grant.complete(
        TrackingAuthorization('https://list.example.org/authorize', 'opaque'),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(service.calls, ['authorize', 'cancel']);
    },
  );

  testWidgets(
    'Cancel and sheet dismissal both release a pending browser callback',
    (tester) async {
      service.rejection = const TrackingFailure(TrackIssue.pending, 'finish');
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tap(tester, 'MyAnimeList');
      await tap(tester, 'Sign in with your browser');
      await tester.enterText(field('tracker-client'), 'public');
      final start = find.text('Open MyAnimeList');
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pump();
      expect(service.calls, ['authorize', 'finish']);
      expect(find.text('Cancel'), findsOneWidget);
      final cancel = find.text('Cancel');
      await tester.ensureVisible(cancel);
      await tester.pump();
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(service.calls, ['authorize', 'finish', 'cancel']);
      expect(start, findsOneWidget);
      service.calls.clear();
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pump();
      Navigator.of(tester.element(start)).pop();
      await tester.pumpAndSettle();
      expect(service.calls, ['authorize', 'finish', 'cancel']);
      expect(service.connected, isEmpty);
    },
  );
}
