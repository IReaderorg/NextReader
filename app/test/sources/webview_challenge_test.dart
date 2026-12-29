import 'dart:async';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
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

Future<(_FakeChallengeWebView, Future<WebViewChallengeSolution?>)> _signIn(
  WidgetTester tester,
) async {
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
  late _FakeChallengeWebView web;
  final result = navigator.currentState!.push<WebViewChallengeSolution?>(
    MaterialPageRoute(
      builder: (_) => WebViewChallengePage(
        request: const WebViewChallengeRequest(
          url: '$_origin/sign-in',
          sessionOnly: true,
        ),
        userAgent: '',
        openWebView:
            ({required url, required userAgent, required onPageChanged}) async {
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
  );
  await tester.pumpAndSettle();
  return (web, result);
}

void main() {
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
                          origin: Uri.parse('https://example.org'),
                          current: () => allowed,
                          changes: signal.stream,
                          openWebView:
                              ({
                                required url,
                                required userAgent,
                                required onPageChanged,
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
        expect(find.text('https://example.org'), findsOneWidget);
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
        var opens = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'close') return null;
          expect(call.method, login ? 'open' : 'render');
          opens++;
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
        expect(opens, 1);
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
        expect(opens, 1);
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
