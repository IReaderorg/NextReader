import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/command_palette.dart';
import 'package:omnira/design/controls.dart';
import 'package:omnira/design/navigation.dart';
import 'package:omnira/features/more/presentation/more_page.dart';
import 'package:omnira/features/preferences/settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

Future<AppStrings> _openMore(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(Omnira(library: PreviewLibrary()));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey(ReaderTab.more)));
  await tester.pumpAndSettle();
  return tester.element(find.byType(MorePage)).l10n;
}

void main() {
  testWidgets(
    'More uses the foreground mark and only advertises desktop shortcuts',
    (tester) async {
      final s = await _openMore(tester);
      final desktop =
          Theme.of(tester.element(find.byType(MorePage))).platform ==
          TargetPlatform.windows;
      final image = tester.widget<Image>(
        find.descendant(
          of: find.byType(BrandMark),
          matching: find.byType(Image),
        ),
      );
      expect(
        (image.image as AssetImage).assetName,
        'assets/mark_foreground.png',
      );
      expect(image.excludeFromSemantics, isTrue);

      await tester.scrollUntilVisible(
        find.text(s.diagnosticsHelp),
        250,
        scrollable: find
            .descendant(
              of: find.byType(MorePage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text(s.diagnosticsHelp), findsOneWidget);
      expect(
        find.text(s.diagnosticsShortcuts),
        desktop ? findsOneWidget : findsNothing,
      );
      // A physical keyboard can still open the action picker on a tablet.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final palette = tester.widget<CommandPaletteDialog>(
        find.byType(CommandPaletteDialog),
      );
      expect(
        palette.actions.any((a) => a.title == s.appHomeShortcuts),
        desktop,
      );
      expect(palette.actions.any((a) => a.shortcut != null), desktop);
      expect(palette.actions.any((a) => a.title == s.settings), isTrue);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets('private mode stays above pushed routes and keeps their state', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    tester.view.padding = const FakeViewPadding(top: 28);
    tester.view.viewPadding = const FakeViewPadding(top: 28);
    addTearDown(tester.view.reset);
    final s = await _openMore(tester);
    final banner = find.byKey(const Key('incognito-banner'));
    expect(banner, findsNothing);
    await tester.tap(find.text(s.incognitoMode));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: banner, matching: find.text(s.incognitoMode)),
      findsOneWidget,
    );
    expect(tester.getTopLeft(banner).dy, 0);
    final height = tester.getSize(banner).height;
    expect(height, greaterThan(28));
    expect(tester.getTopLeft(find.byType(MorePage)).dy, height);

    await tester.ensureVisible(find.text(s.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.settings));
    await tester.pumpAndSettle();
    final page = find.byType(SettingsPage);
    expect(tester.getTopLeft(page).dy, height);
    expect(MediaQuery.paddingOf(tester.element(page)).top, 0);
    final state = tester.state(page);
    final settings = tester.widget<SettingsPage>(page).settings;
    await settings.update(languageTag: 'ar');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    final arabic = tester.element(page).l10n;
    expect(Directionality.of(tester.element(banner)), TextDirection.rtl);
    expect(
      find.descendant(of: banner, matching: find.text(arabic.incognitoMode)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await settings.update(incognito: false);
    await tester.pumpAndSettle();
    expect(banner, findsNothing);
    expect(tester.state(page), same(state));
    expect(MediaQuery.paddingOf(tester.element(page)).top, 28);
    final back = MaterialLocalizations.of(tester.element(page))
        .backButtonTooltip;
    await tester.tap(find.descendant(of: page, matching: find.byTooltip(back)));
    await tester.pumpAndSettle();
    expect(find.byType(MorePage), findsOneWidget);
  });
}
