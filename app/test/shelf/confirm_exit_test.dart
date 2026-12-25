import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'confirmExit defaults false and persists across SharedPreferences restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);

      expect(settings.confirmExit, isFalse);
      await settings.update(confirmExit: true);
      expect(settings.confirmExit, isTrue);

      final reopened = ReadingPreferences(
        await SharedPreferences.getInstance(),
      );
      addTearDown(reopened.dispose);
      expect(reopened.confirmExit, isTrue);
    },
  );

  testWidgets(
    'Library preferences toggles Confirm exit cleanly in 320dp Arabic RTL 2x',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      final library = PreviewLibrary(empty: true);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () =>
                      showLibraryPreferences(context, settings, library, () {}),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Confirm exit'), 200);
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('Confirm exit')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm exit'));
      await tester.pumpAndSettle();
      expect(settings.confirmExit, isTrue);

      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('ar'),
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
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () =>
                      showLibraryPreferences(context, settings, library, () {}),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final ar = tester.element(find.byType(ListView)).l10n;
      await tester.scrollUntilVisible(find.text(ar.optionsConfirmExit), 200);
      await tester.pumpAndSettle();
      expect(find.text(ar.optionsConfirmExit), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Root Back requires two presses within 2s when confirmExit is enabled',
    (tester) async {
      SharedPreferences.setMockInitialValues({'confirmExit.v1': true});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      var pops = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.pop') pops++;
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final store = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        NextReader(library: PreviewLibrary(empty: true), preferences: store),
      );
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(pops, 0);
      expect(find.text('Press Back again to exit.'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(pops, 1);
    },
  );
}
