import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/more/presentation/info_pages.dart';
import 'package:omnira/l10n/app_strings.dart';

void main() {
  testWidgets(
    'AboutPage renders M3 version card, copies build info and opens subpages',
    (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(const MaterialApp(home: AboutPage()));
      await tester.pumpAndSettle();

      final labels = tester.element(find.byType(AboutPage)).l10n;
      expect(find.byType(Card), findsOneWidget);
      expect(find.textContaining('Build type: Debug'), findsOneWidget);
      await tester.tap(find.byTooltip('Copy version info'));
      await tester.pumpAndSettle();
      expect(copied, contains('Omnira v${AboutPage.appVersion}'));
      expect(copied, contains('Debug'));
      expect(find.text('Version info copied to clipboard.'), findsOneWidget);

      expect(find.text(labels.checkForUpdates), findsOneWidget);
      expect(
        labels.aboutReleases.toLowerCase(),
        isNot(labels.checkForUpdates.toLowerCase()),
      );
      final releases = find.text('GitHub releases');
      await tester.ensureVisible(releases);
      await tester.pumpAndSettle();
      await tester.tap(releases);
      await tester.pumpAndSettle();
      expect(find.text(labels.aboutExternal), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        endsWith('/releases'),
      );
      await tester.tap(find.text(labels.cancel));
      await tester.pumpAndSettle();

      final star = find.text(labels.aboutStarProject);
      await tester.scrollUntilVisible(star, 200);
      await tester.pumpAndSettle();
      expect(find.text(labels.aboutStarHint), findsOneWidget);
      await tester.tap(star.hitTestable());
      await tester.pumpAndSettle();
      expect(find.text(labels.aboutExternal), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        'https://github.com/IReaderorg/Omnira',
      );
      await tester.tap(find.text(labels.cancel));
      await tester.pumpAndSettle();

      final changelog = find.text('Changelog');
      await tester.scrollUntilVisible(changelog, 200);
      await tester.pumpAndSettle();
      await tester.tap(changelog.hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(ChangelogPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      final help = find.text('Help & FAQ');
      await tester.scrollUntilVisible(help, 200);
      await tester.pumpAndSettle();
      await tester.tap(help.hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(HelpPage), findsOneWidget);
    },
  );

  testWidgets('AboutPage fits 320dp Arabic RTL 2x without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2.0)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home: const AboutPage(),
      ),
    );
    await tester.pumpAndSettle();

    final ar = tester.element(find.byType(AboutPage)).l10n;
    expect(find.byTooltip(ar.optionsCopyVersionInfo), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
