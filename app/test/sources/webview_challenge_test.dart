import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/webview_handoff.dart';
import 'package:nextreader/features/sources/presentation/challenge/challenge_webview_types.dart';
import 'package:nextreader/features/sources/presentation/challenge/webview_challenge_page.dart';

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
  bool disposed = false;

  @override
  Widget build(BuildContext context) =>
      const Center(child: Text('Embedded Native WebView'));

  @override
  Future<void> reload() async {
    reloadCount++;
  }

  @override
  Future<String> currentUrl() async => url;

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async =>
      currentStatus;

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
    return harvested;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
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
                              userAgent: 'NextReader-Test/1.0',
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
            userAgent: 'NextReader-Test/1.0',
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
            userAgent: 'NextReader-Test/1.0',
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
