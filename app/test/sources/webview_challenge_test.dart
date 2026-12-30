import 'dart:async';

import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/webview_handoff.dart';
import 'package:omnira/features/sources/presentation/challenge/challenge_session.dart';
import 'package:omnira/features/sources/presentation/challenge/challenge_webview_types.dart';
import 'package:omnira/features/sources/presentation/challenge/webview_challenge_page.dart';
import 'package:omnira/l10n/app_strings.dart';

final class _FakeChallengeWebView implements ChallengeWebView {
  _FakeChallengeWebView({
    required this.url,
    required this.onPageChanged,
    required this.currentStatus,
  });

  final String url;
  final VoidCallback onPageChanged;
  ChallengePageStatus currentStatus;
  final String html = '<html><body><h1>Verified Novel Page</h1></body></html>';
  final List<HarvestedCookie> harvested = const [
    HarvestedCookie(
      name: 'cf_clearance',
      value: 'token-123',
      domain: 'example.org',
    ),
  ];
  int reloadCount = 0;
  bool failCapture = false;
  int captures = 0;
  int cookieReads = 0;
  Completer<String>? capture;
  Completer<List<HarvestedCookie>>? pendingCookies;
  String? location;
  int statusChecks = 0;
  String? lastSelector;
  bool disposed = false;

  @override
  Widget build(BuildContext context) =>
      const Center(child: Text('Embedded Native WebView'));

  @override
  Future<void> reload() async {
    reloadCount++;
  }

  @override
  Future<String> currentUrl() async => location ?? url;

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async {
    statusChecks++;
    lastSelector = waitSelector;
    return currentStatus;
  }

  @override
  Future<String> documentHtml() async {
    captures++;
    if (failCapture) throw StateError('private-cookie?token=private-value');
    final pending = capture;
    if (pending != null) return pending.future;
    return html;
  }

  @override
  Future<List<HarvestedCookie>> cookies() async {
    cookieReads++;
    final pending = pendingCookies;
    if (pending != null) return pending.future;
    return harvested;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

const _origin = 'https://example.org:8443';

final class _HistoryWebView extends _FakeChallengeWebView
    implements ChallengeNavigation {
  _HistoryWebView({
    required super.url,
    required super.onPageChanged,
    required super.currentStatus,
  });

  int backCount = 0;
  String? next;

  @override
  Future<({bool back, bool forward})> historyState() async =>
      (back: location != null, forward: next != null);

  @override
  Future<bool> forward() async {
    if (next == null) return false;
    location = next;
    next = null;
    onPageChanged();
    return true;
  }

  @override
  Future<bool> back() async {
    backCount++;
    if (location == null) return false;
    next = location;
    location = null;
    onPageChanged();
    return true;
  }
}

Future<(_FakeChallengeWebView, Future<WebViewChallengeSolution?>)> _signIn(
  WidgetTester tester, {
  WebViewChallengeRequest? prompt,
  Uri? publicPage,
  bool chapterCapture = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      locale: const Locale('es'),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: const Text('Previous screen'),
    ),
  );
  // The Spanish catalog loads before MaterialApp mounts its navigator.
  await tester.pumpAndSettle();
  expect(find.text('Previous screen'), findsOneWidget);
  final opened = <({bool render, bool publicCapture})>[];
  _FakeChallengeWebView? web;
  Future<ChallengeWebView> open({
    required String url,
    required String userAgent,
    required VoidCallback onPageChanged,
    required bool render,
    required bool publicCapture,
  }) async {
    opened.add((render: render, publicCapture: publicCapture));
    return web = _FakeChallengeWebView(
      url: url,
      onPageChanged: onPageChanged,
      currentStatus: ChallengePageStatus(
        url: url,
        title: '',
        ready: true,
        reason: 'ready',
      ),
    );
  }

  final result = navigator.currentState!.push<WebViewChallengeSolution?>(
    MaterialPageRoute(
      builder: (_) => publicPage != null
          ? WebViewChallengePage.publicPage(
              url: publicPage,
              chapterCapture: chapterCapture,
              openWebView: open,
              current: () => true,
              changes: const Stream<void>.empty(),
            )
          : WebViewChallengePage(
              request:
                  prompt ??
                  const WebViewChallengeRequest(
                    url: '$_origin/sign-in',
                    sessionOnly: true,
                  ),
              userAgent: '',
              openWebView: open,
            ),
    ),
  );
  await tester.pumpAndSettle();
  // The adapter translates opener failures into UI state. Assert outside
  // that boundary so a mismatched mode reports the actual browser request.
  expect(opened, [
    (
      render: publicPage != null || prompt?.sessionOnly == false,
      publicCapture: publicPage != null || prompt?.renderedRead == true,
    ),
  ]);
  expect(web?.url, publicPage?.toString() ?? prompt?.url ?? '$_origin/sign-in');
  return (web!, result);
}

void main() {
  testWidgets(
    'an interrupted read needs Fetch on its exact page, without cookies',
    (tester) async {
      const id = '0123456789abcdef0123456789abcdef';
      const target = '$_origin/catalog?q=sample&page=2';
      final request = const WebViewChallengeRequest(
        url: target,
        waitSelector: '.catalog',
        timeoutMs: 30000,
        readScope: id,
      ).forReceipt('read1.$id.$id');
      final (web, result) = await _signIn(tester, prompt: request);
      await tester.pump(const Duration(seconds: 2));
      expect(web.statusChecks, 0);
      expect(web.captures, 0);
      final labels = tester.element(find.byType(WebViewChallengePage)).l10n;
      expect(labels.sourceFetchPage, 'Obtener página');
      expect(find.text(labels.continueAction), findsNothing);
      web.location = '$_origin/catalog?q=sample&page=1';
      web.onPageChanged();
      await tester.tap(find.text(labels.sourceFetchPage));
      await tester.pumpAndSettle();
      expect(web.captures, 0);
      expect(web.lastSelector, '.catalog');
      web.location = target;
      web.onPageChanged();
      await tester.tap(find.text(labels.sourceFetchPage));
      await tester.pumpAndSettle();
      final selected = await result;
      expect(selected?.html, web.html);
      expect(selected?.finalUrl, target);
      expect(selected?.cookies, isEmpty);
      expect(web.captures, 1);
      expect(web.cookieReads, 0);
    },
  );

  testWidgets('Close discards a pending Fetch for a scoped read', (
    tester,
  ) async {
    const id = '0123456789abcdef0123456789abcdef';
    final prompt = const WebViewChallengeRequest(
      url: '$_origin/catalog?q=sample&page=2',
      readScope: id,
    ).forReceipt('read1.$id.$id');
    final (web, result) = await _signIn(tester, prompt: prompt);
    final labels = tester.element(find.byType(WebViewChallengePage)).l10n;
    final pending = web.capture = Completer<String>();
    await tester.tap(find.text(labels.sourceFetchPage));
    await tester.pump();
    expect(web.captures, 1);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    pending.complete(web.html);
    await tester.pumpAndSettle();
    expect(web.disposed, isTrue);
    expect(web.cookieReads, 0);
    expect(web.captures, 1);
    expect(find.text('Previous screen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'only a matching host receipt selects manual rendered-page delivery',
    () {
      const id = '0123456789abcdef0123456789abcdef';
      const other = '11111111111111111111111111111111';
      const request = WebViewChallengeRequest(
        url: '$_origin/chapter/2',
        readScope: id,
      );
      expect(request.renderedRead, isFalse);
      expect(request.forReceipt('read1.$id.$other').renderedRead, isTrue);
      for (final bad in [
        'read1.$other.$id',
        'read1.$id.',
        'read1.$id.0123456789abcdef0123456789abcdeg',
      ]) {
        expect(() => request.forReceipt(bad), throwsFormatException);
      }
    },
  );
  testWidgets(
    'chapter fetch needs a gesture on the selected page and returns no cookies',
    (tester) async {
      final target = Uri.parse('$_origin/work/1/chapter/2');
      final (web, result) = await _signIn(
        tester,
        publicPage: target,
        chapterCapture: true,
      );
      final labels = tester.element(find.byType(WebViewChallengePage)).l10n;
      final action = find.text(labels.bookWebChapterContent);
      expect(action, findsOneWidget);
      expect(find.byTooltip(labels.bookWebActions), findsNothing);
      expect(web.captures, 0);
      web.location = '$_origin/work/1/chapter/3';
      web.onPageChanged();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(web.captures, 0);
      web.location = target.toString();
      web.onPageChanged();
      await tester.tap(action);
      await tester.pumpAndSettle();
      final selected = await result;
      expect(selected?.finalUrl, target.toString());
      expect(selected?.html, web.html);
      expect(selected?.cookies, isEmpty);
      expect(web.cookieReads, 0);
    },
  );

  testWidgets('public book fetch waits for a press and never reads cookies', (
    tester,
  ) async {
    final target = Uri.parse('$_origin/work/1');
    final (web, result) = await _signIn(tester, publicPage: target);
    final labels = tester.element(find.byType(WebViewChallengePage)).l10n;
    await tester.pump(const Duration(seconds: 3));
    expect(web.statusChecks, 0);
    expect(web.captures, 0);
    expect(find.byTooltip(labels.bookWebsite), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.byIcon(Icons.bookmark_add_outlined), findsOneWidget);
    expect(find.text(labels.safeVerifyInstructions), findsNothing);
    await tester.tap(find.byTooltip(labels.safeVerifyReload));
    await tester.pumpAndSettle();
    expect(web.reloadCount, 1);
    expect(web.statusChecks, 0);
    web.location = '$_origin/work/2';
    web.onPageChanged();
    await tester.tap(find.byTooltip(labels.bookWebActions));
    await tester.pumpAndSettle();
    expect(web.captures, 0);
    expect(web.cookieReads, 0);
    web.location = target.toString();
    web.onPageChanged();
    await tester.tap(find.byTooltip(labels.bookWebActions));
    await tester.pumpAndSettle();
    final selected = await result;
    expect(selected?.finalUrl, target.toString());
    expect(selected?.html, web.html);
    expect(selected?.cookies, isEmpty);
    expect(web.captures, 1);
    expect(web.cookieReads, 0);
  });

  testWidgets(
    'navigation invalidates a pending public fetch without automatic retries',
    (tester) async {
      final target = Uri.parse('$_origin/work/1');
      final (web, result) = await _signIn(tester, publicPage: target);
      final labels = tester.element(find.byType(WebViewChallengePage)).l10n;
      web.capture = Completer<String>();
      await tester.tap(find.byTooltip(labels.bookWebActions));
      await tester.pump();
      expect(web.captures, 1);
      web.location = '$_origin/login';
      web.onPageChanged();
      web.capture!.complete(web.html);
      await tester.pump(const Duration(seconds: 3));
      expect(web.captures, 1);
      expect(web.statusChecks, 1);
      expect(web.cookieReads, 0);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    },
  );

  testWidgets('a stale public page expires without reading the document', (
    tester,
  ) async {
    final (web, result) = await _signIn(
      tester,
      publicPage: Uri.parse('$_origin/work/1'),
    );
    await tester.pump(const Duration(seconds: 181));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(web.captures, 0);
    expect(web.statusChecks, 0);
    expect(web.cookieReads, 0);
    expect(web.disposed, isTrue);
  });

  testWidgets('Android public capture rejects cookie-bearing replies', (
    tester,
  ) async {
    const channel = MethodChannel('dev.omnira/source_session');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final url = Uri.parse('$_origin/work/1');
    var withCookies = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'render');
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['publicCapture'], isTrue);
      expect(args['selector'], '.body');
      expect(args.containsKey('agent'), isFalse);
      return {
        'finalUrl': url.toString(),
        'html': '<p>Public</p>',
        'cookies': [
          if (withCookies) {'name': 'synthetic'},
        ],
      };
    });
    Future<WebViewChallengeSolution?> fetch() => openAndroidSession(
      url,
      title: 'Book',
      confirm: 'Fetch',
      cancel: 'Close',
      render: true,
      publicCapture: true,
      selector: '.body',
      visit: '1',
    );
    expect((await fetch())?.cookies, isEmpty);
    withCookies = true;
    await expectLater(fetch(), throwsFormatException);
  });

  testWidgets('a reviewed API shows both origins and never inspects its DOM', (
    tester,
  ) async {
    const scope = '0123456789abcdef0123456789abcdef';
    const nonce = '1123456789abcdef0123456789abcdef';
    const api = 'https://api.example.org:8443';
    final prompt = const WebViewChallengeRequest(
      url: '$_origin/verify?item=7',
      readScope: scope,
    ).forReceipt('verify1.$scope.$nonce|$api');
    final (web, result) = await _signIn(tester, prompt: prompt);
    final labels = sourceSiteLabels(
      tester.element(find.byType(WebViewChallengePage)),
    );
    expect(find.text(labels.consent), findsOneWidget);
    expect(find.text(_origin), findsOneWidget);
    expect(find.text(api), findsOneWidget);
    expect(find.textContaining(nonce), findsNothing);
    expect(find.textContaining('item=7'), findsNothing);
    expect(web.url, '$_origin/verify?item=7');
    expect(web.cookieReads, 0);
    web.location = '$_origin/reader?state=private';
    web.onPageChanged();
    await tester.tap(find.text(labels.confirm));
    await tester.pumpAndSettle();
    final solution = (await result)!;
    expect(solution.finalUrl, '$_origin/reader');
    expect(solution.html, isEmpty);
    expect(solution.cookies.single.domain, 'example.org');
    expect(web.statusChecks, 0);
    expect(web.captures, 0);
    expect(web.cookieReads, 1);
  });

  testWidgets('Android API review preserves only browser cookie metadata', (
    tester,
  ) async {
    const channel = MethodChannel('dev.omnira/source_session');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const api = 'https://api.example.org:8443';
    final cookie = <String, Object>{
      'name': 'test',
      'value': 'synthetic',
      'domain': '.example.org',
      'path': '/read',
      'secure': true,
      'expiresAtUnix': 4070908800,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'open');
      final arguments = call.arguments as Map<Object?, Object?>;
      expect(arguments['apiOrigin'], api);
      expect(arguments['url'], '$_origin/verify');
      expect(arguments.containsKey('selector'), isFalse);
      return {
        'finalUrl': '$_origin/read/7',
        'cookies': [cookie],
      };
    });
    Future<WebViewChallengeSolution?> capture({bool render = false}) =>
        openAndroidSession(
          Uri.parse('$_origin/verify'),
          apiOrigin: api,
          title: 'Review',
          confirm: 'Continue',
          cancel: 'Cancel',
          render: render,
        );
    final result = (await capture())!;
    expect(result.cookies.single.domain, '.example.org');
    expect(result.cookies.single.expiresAtUnix, 4070908800);
    expect(result.html, isEmpty);
    cookie['expiresAtUnix'] = 0;
    await expectLater(capture(), throwsFormatException);
    cookie['expiresAtUnix'] = 'bad expiry';
    await expectLater(capture(), throwsFormatException);
    await expectLater(capture(render: true), throwsFormatException);
  });

  testWidgets(
    'Back and Reload stay in the isolated browser and Close never confirms',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: const Text('Reader'),
        ),
      );
      await tester.pumpAndSettle();
      late _HistoryWebView web;
      final result = nav.currentState!.push<bool>(
        MaterialPageRoute(
          builder: (_) => WebViewChallengePage.site(
            origin: Uri.parse('$_origin/book?q=7'),
            current: () => true,
            changes: const Stream<void>.empty(),
            openWebView:
                ({
                  required url,
                  required userAgent,
                  required onPageChanged,
                  required render,
                  required publicCapture,
                }) async => web = _HistoryWebView(
                  url: url,
                  onPageChanged: onPageChanged,
                  currentStatus: ChallengePageStatus(
                    url: url,
                    title: '',
                    ready: true,
                    reason: 'ready',
                  ),
                ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = sourceSiteLabels(
        tester.element(find.byType(WebViewChallengePage)),
      );
      web.location = '$_origin/next';
      web.onPageChanged();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(labels.back));
      await tester.pumpAndSettle();
      expect(web.backCount, 1);
      expect(await web.currentUrl(), '$_origin/book?q=7');
      final strings = tester.element(find.byType(WebViewChallengePage)).l10n;
      await tester.tap(find.byTooltip(strings.bookWebForward));
      await tester.pumpAndSettle();
      expect(await web.currentUrl(), '$_origin/next');
      await tester.tap(find.byTooltip(labels.reload));
      await tester.pumpAndSettle();
      expect(web.reloadCount, 1);
      expect(find.text(labels.confirm), findsOneWidget);
      await tester.tap(find.byTooltip(labels.close));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(web.disposed, isTrue);
      expect(web.cookieReads, 0);
      expect(web.captures, 0);
    },
  );

  testWidgets(
    'Continue rechecks after timeout and only accepts the requested document',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('Reader')),
      );
      const target = '$_origin/chapter?id=7';
      late _FakeChallengeWebView web;
      final result = nav.currentState!.push<WebViewChallengeSolution?>(
        MaterialPageRoute(
          builder: (_) => WebViewChallengePage(
            request: const WebViewChallengeRequest(url: target, timeoutMs: 0),
            userAgent: 'Omnira-Test/1.0',
            openWebView:
                ({
                  required url,
                  required userAgent,
                  required onPageChanged,
                  required render,
                  required publicCapture,
                }) async => web = _FakeChallengeWebView(
                  url: url,
                  onPageChanged: onPageChanged,
                  currentStatus: const ChallengePageStatus(
                    url: target,
                    title: '',
                    ready: false,
                    reason: 'challenge',
                  ),
                ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      final s = tester.element(find.byType(WebViewChallengePage)).l10n;
      final proceed = find.text(s.continueAction);
      final checks = web.statusChecks;
      await tester.tap(proceed);
      await tester.pump();
      expect(web.statusChecks, greaterThan(checks));
      expect(web.captures, 0);
      web.currentStatus = const ChallengePageStatus(
        url: '$_origin/login',
        title: '',
        ready: true,
        reason: 'ready',
      );
      await tester.tap(proceed);
      await tester.pump();
      expect(web.captures, 0);
      expect(web.cookieReads, 0);
      web.currentStatus = const ChallengePageStatus(
        url: target,
        title: '',
        ready: true,
        reason: 'ready',
      );
      await tester.tap(proceed);
      await tester.pumpAndSettle();
      expect((await result)?.html, web.html);
      expect(web.cookieReads, 1);
      expect(web.captures, 1);
    },
  );

  testWidgets(
    'a plain visit confirms only the visible origin and closes on revocation',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final signal = StreamController<void>.broadcast(sync: true);
      addTearDown(signal.close);
      var allowed = true;
      final results = <bool?>[];
      late _FakeChallengeWebView web;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  results.add(
                    await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => WebViewChallengePage.site(
                          origin: Uri.parse('https://example.org/book?id=7'),
                          current: () => allowed,
                          changes: signal.stream,
                          openWebView:
                              ({
                                required url,
                                required userAgent,
                                required onPageChanged,
                                required render,
                                required publicCapture,
                              }) async {
                                return web = _FakeChallengeWebView(
                                  url: url,
                                  onPageChanged: onPageChanged,
                                  currentStatus: ChallengePageStatus(
                                    url: url,
                                    title: '',
                                    ready: true,
                                    reason: 'ready',
                                  ),
                                );
                              },
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Visit'),
              ),
            ),
          ),
        ),
      );
      for (final revoke in [false, true]) {
        await tester.tap(find.text('Visit'));
        await tester.pumpAndSettle();
        expect(web.url, 'https://example.org/book?id=7');
        expect(find.text('https://example.org'), findsOneWidget);
        expect(find.textContaining('id=7'), findsNothing);
        web.location = 'https://example.org/account?state=private';
        web.onPageChanged();
        await tester.pump(const Duration(seconds: 3));
        if (revoke) {
          allowed = false;
          signal.add(null);
        } else {
          await tester.tap(
            find.text(
              tester
                  .element(find.byType(WebViewChallengePage))
                  .l10n
                  .continueAction,
            ),
          );
        }
        await tester.pumpAndSettle();
        expect(web.statusChecks, 0);
        expect(web.captures, 0);
        expect(web.cookieReads, 0);
        expect(web.disposed, isTrue);
      }
      expect(results, [true, null]);
    },
  );

  testWidgets(
    'navigation during a rendered return never reads cookies or forwards a different chapter',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late _FakeChallengeWebView web;
      const target = 'https://example.org/chapter?id=7';
      await tester.pumpWidget(
        MaterialApp(
          home: WebViewChallengePage(
            request: const WebViewChallengeRequest(url: target),
            userAgent: 'Omnira-Test/1.0',
            openWebView:
                ({
                  required url,
                  required userAgent,
                  required onPageChanged,
                  required render,
                  required publicCapture,
                }) async {
                  return web = _FakeChallengeWebView(
                    url: url,
                    onPageChanged: onPageChanged,
                    currentStatus: const ChallengePageStatus(
                      url: target,
                      title: '',
                      ready: true,
                      reason: 'ready',
                    ),
                  )..capture = Completer<String>();
                },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(web.captures, 1);
      web.location = 'https://example.org/chapter?id=8';
      web.onPageChanged();
      web.capture!.complete(web.html);
      await tester.pumpAndSettle();
      expect(web.cookieReads, 0);
      expect(web.captures, 1);
      expect(find.byType(WebViewChallengePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final interruptedAgain in [false, true]) {
    testWidgets(
      'rendered handoff retries one replaced document, repeated navigation: $interruptedAgain',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(navigatorKey: navigator, home: const Text('Reader')),
        );
        final first = Completer<String>();
        final second = Completer<String>();
        late _FakeChallengeWebView web;
        final result = navigator.currentState!.push<WebViewChallengeSolution?>(
          MaterialPageRoute(
            builder: (_) => WebViewChallengePage(
              request: const WebViewChallengeRequest(url: '$_origin/chapter/7'),
              userAgent: 'Omnira-Test/1.0',
              openWebView:
                  ({
                    required url,
                    required userAgent,
                    required onPageChanged,
                    required render,
                    required publicCapture,
                  }) async {
                    return web = _FakeChallengeWebView(
                      url: url,
                      onPageChanged: onPageChanged,
                      currentStatus: ChallengePageStatus(
                        url: url,
                        title: '',
                        ready: true,
                        reason: 'ready',
                      ),
                    )..capture = first;
                  },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(web.captures, 1);
        web.capture = second;
        web.onPageChanged();
        web.onPageChanged();
        first.complete('<p>obsolete</p>');
        await tester.pump();
        expect(web.cookieReads, 0);
        await tester.pump(const Duration(seconds: 1));
        expect(web.captures, 2);
        if (interruptedAgain) web.onPageChanged();
        second.complete(web.html);
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(web.captures, 2);
        if (interruptedAgain) {
          expect(web.cookieReads, 0);
          navigator.currentState!.pop();
        } else {
          expect(web.cookieReads, 1);
        }
        await tester.pumpAndSettle();
        expect((await result)?.html, interruptedAgain ? isNull : web.html);
      },
    );
  }

  for (final outcome in ['render', 'login', 'back', 'revoke', 'suspend']) {
    testWidgets(
      'Android handoff waits for Flutter focus and respects $outcome',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        const channel = MethodChannel('dev.omnira/source_session');
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final reply = Completer<Map<String, Object>>();
        final login = outcome == 'login';
        // Keep assertions outside the platform callback. The route catches
        // channel errors and isn't necessarily onstage during its first frame.
        final opens = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'close') return null;
          opens.add(call);
          return reply.future;
        });
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(navigatorKey: navigator, home: const Text('Reader')),
        );
        final returns = <WebViewChallengeSolution?>[];
        var current = true;
        bool selected() => current;
        const url = '$_origin/chapter/7';
        final pending = navigator.currentState!.push<WebViewChallengeSolution?>(
          MaterialPageRoute(
            builder: (_) => WebViewChallengePage(
              request: WebViewChallengeRequest(url: url, sessionOnly: login),
              userAgent: 'Omnira-Test/1.0',
              current: selected,
            ),
          ),
        );
        unawaited(pending.then(returns.add));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(opens, hasLength(1));
        expect(opens.single.method, login ? 'open' : 'render');
        final labels = sourceSiteLabels(
          tester.element(find.byType(WebViewChallengePage)),
        );
        final arguments = opens.single.arguments as Map;
        expect(arguments['url'], url);
        expect(arguments['reload'], labels.reload);
        expect(arguments['back'], labels.back);
        expect(arguments['confirm'], labels.confirm);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        reply.complete({
          'finalUrl': url,
          if (!login) 'html': '<p>chapter</p>',
          'cookies': [
            {
              'name': 'session',
              'value': 'synthetic',
              'domain': 'example.org',
              'path': '/',
              'secure': true,
            },
          ],
        });
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(returns, isEmpty);
        if (outcome == 'back') navigator.currentState!.pop();
        if (outcome == 'revoke') current = false;
        if (outcome == 'suspend') {
          for (final state in [
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(opens, hasLength(1));
        expect(returns, hasLength(1));
        if (login || outcome == 'render') {
          expect(returns.single?.html, login ? '' : '<p>chapter</p>');
          expect(returns.single?.cookies.single.name, 'session');
        } else {
          expect(returns.single, isNull);
        }
        expect(find.text('Reader'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  test('Android only accepts the requested content page and never imports data from a visit', () async {
    const channel = MethodChannel('dev.omnira/source_session');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final target = Uri.parse('https://example.org/book?a=1');
    var url = target.toString();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'browse') return {'visited': true, 'html': 'private'};
      expect(call.method, 'render');
      return {'finalUrl': url, 'html': '<p>one</p>', 'cookies': <Object>[]};
    });
    Future<WebViewChallengeSolution?> capture() => openAndroidSession(
      target,
      title: 'Page',
      confirm: 'Done',
      cancel: 'Cancel',
      render: true,
    );
    expect((await capture())!.html, '<p>one</p>');
    for (final variant in [
      'https://example.org/book?a=2',
      'https://example.org/login',
      'https://other.example.org/book?a=1',
      'https://example.org/book?a=1#other',
    ]) {
      url = variant;
      await expectLater(capture(), throwsFormatException);
    }
    await expectLater(
      openAndroidSite(
        target,
        title: 'Site',
        confirm: 'Done',
        cancel: 'Cancel',
        back: 'Back',
        visit: 'one',
      ),
      throwsFormatException,
    );
  });

  testWidgets('session handoff is explicit, origin scoped and HTML free', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final (web, result) = await _signIn(tester);
    web.location = '$_origin/done?state=private#private';
    web.onPageChanged();
    await tester.pump(const Duration(seconds: 3));
    final s = tester.element(find.byType(WebViewChallengePage)).l10n;
    expect(find.text(s.sourceSessionConsent), findsOneWidget);
    expect(find.text(_origin), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(web.statusChecks, 0);
    expect(web.captures, 0);
    expect(web.cookieReads, 0);
    await tester.tap(find.text(s.continueAction));
    await tester.pumpAndSettle();
    final solution = (await result)!;
    expect(solution.finalUrl, '$_origin/done');
    expect(solution.html, isEmpty);
    expect(solution.cookies.single.domain, 'example.org');
    expect(web.cookieReads, 1);
    expect(web.captures, 0);
    expect(web.disposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('session refuses a changed origin before reading cookies', (
    tester,
  ) async {
    final (web, result) = await _signIn(tester);
    final s = tester.element(find.byType(WebViewChallengePage)).l10n;
    for (final url in [
      'http://example.org:8443/',
      'https://example.org/',
      'https://example.org.other.test:8443/',
      'https://other.test@example.org:8443/',
    ]) {
      web.location = url;
      await tester.tap(find.text(s.continueAction));
      await tester.pumpAndSettle();
      expect(web.cookieReads, 0);
      expect(web.captures, 0);
      expect(find.text(s.safeVerifyCaptureFailed), findsOneWidget);
    }
    await tester.tap(find.byTooltip(s.cancel));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  for (final leave in [false, true]) {
    testWidgets(
      'late cookies after ${leave ? 'Back' : 'navigation'} are discarded',
      (tester) async {
        final (web, result) = await _signIn(tester);
        final s = tester.element(find.byType(WebViewChallengePage)).l10n;
        final pending = Completer<List<HarvestedCookie>>();
        web.pendingCookies = pending;
        await tester.tap(find.text(s.continueAction));
        await tester.pump();
        expect(web.cookieReads, 1);
        if (leave) {
          await tester.binding.handlePopRoute();
        } else {
          web.onPageChanged();
        }
        pending.complete(web.harvested);
        await tester.pumpAndSettle();
        if (!leave) {
          expect(find.byType(WebViewChallengePage), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(await result, isNull);
        expect(find.text('Previous screen'), findsOneWidget);
        expect(web.captures, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'isolated Android channel accepts only the approved cookie result',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('dev.omnira/source_session');
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final approved = Uri.parse('$_origin/sign-in');
      final reply = <String, Object>{
        'finalUrl': '$_origin/home',
        'cookies': [
          {
            'name': 'session',
            'value': 'synthetic',
            'domain': '.example.org',
            'path': '/',
            'secure': true,
          },
        ],
      };
      Future<WebViewChallengeSolution?> open() => openAndroidSession(
        approved,
        title: 'Review',
        confirm: 'Continue',
        cancel: 'Cancel',
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'open');
        expect(call.arguments, {
          'url': approved.toString(),
          'title': 'Review',
          'confirm': 'Continue',
          'cancel': 'Cancel',
        });
        return reply;
      });
      final accepted = (await open())!;
      expect(accepted.html, isEmpty);
      expect(accepted.cookies.single.domain, 'example.org');
      reply['finalUrl'] = 'https://other.test/';
      await expectLater(open(), throwsFormatException);
      reply['finalUrl'] = '$_origin/home';
      final cookies = reply['cookies'];
      reply['cookies'] = [
        {
          'name': 'session',
          'value': 'synthetic',
          'domain': 'other.test',
          'path': '/',
          'secure': true,
        },
      ];
      await expectLater(open(), throwsFormatException);
      reply['cookies'] = cookies!;
      reply['html'] = 'unexpected';
      await expectLater(open(), throwsFormatException);
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      expect(await open(), isNull);
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'unsupported');
      });
      await expectLater(open(), throwsUnsupportedError);
    },
  );

  for (final cancel in [true, false]) {
    testWidgets(
      'pending verification cannot finish after ${cancel ? 'Back' : 'suspension'}',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(navigatorKey: navigator, home: const SizedBox.shrink()),
        );
        final nav = navigator.currentState!;
        final previous = nav.push<Object?>(
          MaterialPageRoute(builder: (_) => const Text('Previous screen')),
        );
        await tester.pumpAndSettle();
        final capture = Completer<String>();
        late _FakeChallengeWebView web;
        final solution = nav.push<WebViewChallengeSolution?>(
          MaterialPageRoute(
            builder: (_) => WebViewChallengePage(
              request: const WebViewChallengeRequest(
                url: 'https://example.org/book/1',
              ),
              userAgent: 'test',
              openWebView:
                  ({
                    required url,
                    required userAgent,
                    required onPageChanged,
                    required render,
                    required publicCapture,
                  }) async {
                    return web = _FakeChallengeWebView(
                      url: url,
                      onPageChanged: onPageChanged,
                      currentStatus: ChallengePageStatus(
                        url: url,
                        title: '',
                        ready: true,
                        reason: 'ready',
                      ),
                    )..capture = capture;
                  },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(web.captures, 1);
        if (cancel) {
          await tester.binding.handlePopRoute();
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          web.onPageChanged();
          await tester.pump(const Duration(seconds: 2));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        capture.complete(web.html);
        await tester.pumpAndSettle();
        expect(web.cookieReads, 0);
        if (!cancel) {
          expect(find.byType(WebViewChallengePage), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(await solution, isNull);
        expect(web.disposed, isTrue);
        expect(find.text('Previous screen'), findsOneWidget);
        nav.pop();
        await tester.pumpAndSettle();
        expect(await previous, isNull);
      },
    );
  }

  testWidgets(
    'interrupted verification returns a fresh capture only after manual retry',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const SizedBox.shrink()),
      );
      final interrupted = Completer<String>();
      late _FakeChallengeWebView web;
      const request = WebViewChallengeRequest(
        url: 'https://example.org/book/1',
      );
      final solution = navigator.currentState!.push<WebViewChallengeSolution?>(
        MaterialPageRoute(
          builder: (_) => WebViewChallengePage(
            request: request,
            userAgent: 'test',
            openWebView:
                ({
                  required url,
                  required userAgent,
                  required onPageChanged,
                  required render,
                  required publicCapture,
                }) async {
                  return web = _FakeChallengeWebView(
                    url: url,
                    onPageChanged: onPageChanged,
                    currentStatus: ChallengePageStatus(
                      url: url,
                      title: '',
                      ready: true,
                      reason: 'ready',
                    ),
                  )..capture = interrupted;
                },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(web.captures, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      interrupted.complete('<html>Interrupted page</html>');
      web.capture = null;
      await tester.pumpAndSettle();
      web.onPageChanged();
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(WebViewChallengePage), findsOneWidget);
      expect(web.captures, 1);
      expect(web.cookieReads, 0);

      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await tester.pumpAndSettle();
      expect(web.captures, 2);
      expect(web.cookieReads, 1);
      expect(web.disposed, isTrue);
      final result = await solution;
      expect(result?.html, web.html);
      expect(result?.finalUrl, request.url);
      expect(result?.cookies.single.name, 'cf_clearance');
    },
  );

  test('an interrupted read requires the matching request at the same URL', () {
    const id = '0123456789abcdef0123456789abcdef';
    const other = '1123456789abcdef0123456789abcdef';
    WebViewChallengeRequest? request(
      String scope,
    ) => WebViewChallengeRequest.tryParse(
      '$webViewRequiredMarker{"url":"https://example.org/page","read_scope":"$scope"}',
    );
    expect(request('bad'), isNull);
    expect(request('$id$other'), isNull);
    expect(request(id)!.matchesRead('read1.$id.$other'), isTrue);
    expect(request(id)!.matchesRead('read1.$id.'), isFalse);
    expect(request(other)!.matchesRead('read1.$id.$other'), isFalse);
    expect(request(id)!.matchesRead(other), isFalse);
    expect(request(id)!.matchesRead('session1.$id'), isFalse);
    expect(
      const WebViewChallengeRequest(url: 'https://example.org/page')
          .matchesRead('read1.$id.$other'),
      isFalse,
    );
  });

  test('a verification receipt binds its read and one approved API origin', () {
    const scope = '0123456789abcdef0123456789abcdef';
    const nonce = '1123456789abcdef0123456789abcdef';
    const prefix = 'verify1.$scope.$nonce|';
    const site = 'https://example.org';
    const api = 'https://api.example.org';
    const request = WebViewChallengeRequest(
      url: '$site/review',
      readScope: scope,
      waitSelector: 'article',
    );
    for (final target in [site, api]) {
      final receipt = '$prefix$target';
      expect(request.matchesRead(receipt), isTrue);
      final prompt = request.forReceipt(receipt);
      expect(prompt.sessionOnly, isTrue);
      expect(prompt.apiOrigin, target);
      expect(prompt.readScope, scope);
      expect(prompt.url, request.url);
      expect(prompt.waitSelector, isNull);
    }
    for (final receipt in [
      'verify1.$nonce.$scope|$api',
      'verify1.$scope.short|$api',
      'verify1.$scope.0123456789abcdef0123456789abcdeg|$api',
      'verify1.$scope.$nonce',
      prefix,
      '$prefix$api|$site',
      '$prefix$api/private',
      '$prefix$api?query=1',
      '$prefix$api#state',
      '$prefix$api:8443',
      '${prefix}http://api.example.org',
      '${prefix}https://other.test',
      '${prefix}https://api.example.org.other.test',
      '${prefix}https://api.example.org@example.org',
      '${prefix}https://deep.api.example.org',
    ]) {
      expect(request.matchesRead(receipt), isFalse);
      expect(() => request.forReceipt(receipt), throwsFormatException);
    }
    final forged = WebViewChallengeRequest.tryParse(
      '$webViewRequiredMarker{"url":"$site","apiOrigin":"$api","sessionOnly":true}',
    )!;
    expect(forged.apiOrigin, isNull);
    expect(forged.sessionOnly, isFalse);
    expect(forged.matchesRead('$prefix$api'), isFalse);
    expect(() => forged.forReceipt('$prefix$api'), throwsFormatException);
  });

  test('only an API review retains cookie scope, visible path and expiry', () {
    const site = 'https://example.org';
    const target = 'https://api.example.org';
    const visible = '$site/chapters/7?state=private';
    final approved = Uri.parse('$site/review');
    const cookies = [
      HarvestedCookie(
        name: 'first',
        value: 'synthetic',
        domain: 'example.org',
        expiresAtUnix: 4070908800,
      ),
      HarvestedCookie(
        name: 'second',
        value: 'synthetic',
        domain: '.example.org',
        path: '/chapters',
      ),
    ];
    final plain = sessionResult(approved, visible, cookies);
    expect(plain.cookies.last.domain, 'example.org');
    final result = sessionResult(approved, visible, cookies, apiOrigin: target);
    expect(result.finalUrl, '$site/chapters/7');
    expect(result.html, isEmpty);
    expect(result.cookies.first.domain, 'example.org');
    expect(result.cookies.first.expiresAtUnix, 4070908800);
    expect(result.cookies.last.domain, '.example.org');
    for (final rejected in [
      const HarvestedCookie(
        name: 'old',
        value: 'x',
        domain: 'example.org',
        expiresAtUnix: 1,
      ),
      const HarvestedCookie(name: 'api', value: 'x', domain: 'api.example.org'),
      const HarvestedCookie(name: 'peer', value: 'x', domain: '.other.org'),
      const HarvestedCookie(
        name: 'path',
        value: 'x',
        domain: '.example.org',
        path: '/chapter',
      ),
      const HarvestedCookie(
        name: '__Host-x',
        value: 'x',
        domain: '.example.org',
      ),
    ]) {
      expect(
        () => sessionResult(approved, visible, [rejected], apiOrigin: target),
        throwsFormatException,
      );
    }
  });

  test('WebViewChallengeRequest.tryParse extracts embedded Rust host marker', () {
    final parsed = WebViewChallengeRequest.tryParse(
      'source error: $webViewRequiredMarker{"url":"https://example.org/book/1","wait_selector":"h1","timeout_ms":30000}',
    );
    expect(parsed, isNotNull);
    expect(parsed!.url, 'https://example.org/book/1');
    expect(parsed.host, 'example.org');
    expect(parsed.waitSelector, 'h1');
    expect(parsed.timeoutMs, 30000);
    expect(WebViewChallengeRequest.tryParse('ordinary error'), isNull);
  });

  testWidgets(
    'WebViewChallengePage stays interactive on challenge, reloads, and returns HTML + cookies when ready',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late _FakeChallengeWebView fake;
      WebViewChallengeSolution? result;
      const request = WebViewChallengeRequest(
        url: 'https://example.org/book/1',
        waitSelector: 'h1',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await Navigator.of(context)
                        .push<WebViewChallengeSolution?>(
                          MaterialPageRoute(
                            builder: (_) => WebViewChallengePage(
                              request: request,
                              userAgent: 'Omnira-Test/1.0',
                              openWebView:
                                  ({
                                    required url,
                                    required userAgent,
                                    required onPageChanged,
                                    required render,
                                    required publicCapture,
                                  }) async {
                                    fake = _FakeChallengeWebView(
                                      url: url,
                                      onPageChanged: onPageChanged,
                                      currentStatus: const ChallengePageStatus(
                                        url: 'https://example.org/book/1',
                                        title: 'Just a moment...',
                                        ready: false,
                                        reason: 'challenge',
                                      ),
                                    );
                                    return fake;
                                  },
                            ),
                          ),
                        );
                  },
                  child: const Text('Open verification'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open verification'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Verify you are human'), findsOneWidget);
      expect(find.text('Embedded Native WebView'), findsOneWidget);
      expect(find.textContaining('Checking your browser'), findsOneWidget);

      await tester.tap(find.byTooltip('Reload page'));
      await tester.pump();
      expect(fake.reloadCount, 1);

      // Simulate user clearing the challenge -> page notifies ready -> auto-harvests cookies + HTML.
      fake.currentStatus = const ChallengePageStatus(
        url: 'https://example.org/book/1',
        title: 'Verified Novel Page',
        ready: true,
        reason: 'ready',
      );
      fake.onPageChanged();
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.finalUrl, 'https://example.org/book/1');
      expect(result!.html, contains('Verified Novel Page'));
      expect(result!.cookies.single.name, 'cf_clearance');
      expect(fake.disposed, isTrue);
    },
  );

  testWidgets(
    'a failed handoff waits for a manual retry without exposing the cause',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late _FakeChallengeWebView fake;
      await tester.pumpWidget(
        MaterialApp(
          home: WebViewChallengePage(
            request: const WebViewChallengeRequest(
              url: 'https://fixture.example.test/private-path',
            ),
            userAgent: 'Omnira-Test/1.0',
            openWebView:
                ({
                  required url,
                  required userAgent,
                  required onPageChanged,
                  required render,
                  required publicCapture,
                }) async {
                  fake = _FakeChallengeWebView(
                    url: url,
                    onPageChanged: onPageChanged,
                    currentStatus: ChallengePageStatus(
                      url: url,
                      title: 'private-page',
                      ready: true,
                      reason: 'ready',
                    ),
                  )..failCapture = true;
                  return fake;
                },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(fake.captures, 1);
      expect(
        find.textContaining('Could not finish verification'),
        findsOneWidget,
      );
      expect(find.textContaining('private-'), findsNothing);
      fake.onPageChanged();
      await tester.pump(const Duration(seconds: 2));
      expect(fake.captures, 1);
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await tester.pumpAndSettle();
      expect(fake.captures, 2);
      expect(find.textContaining('private-'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(fake.disposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WebViewChallengePage shows clean fallback when platform is unsupported',
    (tester) async {
      const request = WebViewChallengeRequest(
        url: 'https://example.org/book/2',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: WebViewChallengePage(
            request: request,
            userAgent: 'Omnira-Test/1.0',
            openWebView: ({
              required url,
              required userAgent,
              required onPageChanged,
              required render,
              required publicCapture,
            }) async => throw UnsupportedError('No embedded browser'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Verification needs a native browser.'), findsOneWidget);
      expect(find.text('Continue'), findsNothing);
    },
  );
}
