import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/webview_handoff.dart';
import 'package:omnira/features/sources/presentation/challenge/challenge_webview_stub.dart'
    as browser;
import 'package:omnira/features/sources/presentation/challenge/webview_challenge_page.dart';
import 'package:omnira/l10n/app_strings.dart';

void main() {
  testWidgets(
    'browser fallback never polls or offers an inert Continue button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: const WebViewChallengePage(
            request: WebViewChallengeRequest(
              url: 'https://fixture.example.test/private-path',
            ),
            userAgent: 'Omnira-Test/1.0',
            openWebView: browser.openChallengeWebView,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('La verificación requiere un navegador integrado.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);
      expect(find.textContaining('private-'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'verification failures show recovery without a private URL or exception',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const request = WebViewChallengeRequest(
        url: 'https://fixture.example.test/private-path?token=private-query',
      );
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: WebViewChallengePage(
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
                  calls++;
                  expect(url, request.url);
                  throw StateError('private-cookie $url');
                },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('private-'), findsNothing);
      expect(find.byType(SelectableText), findsNothing);
      expect(find.text('https://fixture.example.test'), findsOneWidget);
      expect(
        find.text('No se pudo abrir el navegador de verificación.'),
        findsOneWidget,
      );
      final retry = tester
          .element(find.byType(WebViewChallengePage))
          .l10n
          .tryAgain;
      await tester.tap(find.text(retry));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.textContaining('private-'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
