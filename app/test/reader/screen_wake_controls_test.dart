import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/features/reader/presentation/preferences_sheet.dart';
import 'package:omnira/settings.dart';

Widget _app(Widget body) => MaterialApp(
  locale: AppStrings.localeFor('es'),
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  localeListResolutionCallback: AppStrings.resolve,
  home: body,
);

void main() {
  testWidgets(
    'the sheet and reader settings disable unsupported wake requests',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.update(keepScreenOn: true);
      await tester.pumpWidget(
        _app(Scaffold(body: PreferencesSheet(settings: settings))),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(PreferencesSheet)).l10n;
      await tester.tap(find.text(labels.general));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text(labels.displaySettings),
        200,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.displaySettings));
      await tester.pumpAndSettle();

      Future<void> check() async {
        final awake = find.text(labels.keepScreenOn);
        await tester.scrollUntilVisible(
          awake,
          200,
          scrollable: find
              .byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              )
              .first,
        );
        await tester.pumpAndSettle();
        final tile = tester.widget<SwitchListTile>(
          find.ancestor(of: awake, matching: find.byType(SwitchListTile)),
        );
        expect(tile.onChanged, isNull);
        expect(tile.value, isFalse);
        expect(find.text('No disponible en este dispositivo.'), findsOneWidget);
        expect(settings.keepScreenOn, isTrue);
      }

      await check();
      await tester.scrollUntilVisible(
        find.text(labels.showCurrentTime),
        -120,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.showCurrentTime));
      await tester.pumpAndSettle();
      expect(settings.showCurrentTime, isTrue);
      final context = tester.element(find.byType(PreferencesSheet));
      final page = showReaderPreferences(context, settings);
      await tester.pumpAndSettle();
      await check();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await page;
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    skip: kIsWeb,
  );

  testWidgets(
    'the foreground reader releases and reacquires, and localizes denial',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      const channel = MethodChannel('dev.omnira.app/display');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <bool>[];
      var denied = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'keepScreenOn');
        final enabled = call.arguments as bool;
        calls.add(enabled);
        if (enabled && denied) {
          throw PlatformException(code: 'no', message: 'private path');
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Local', 'Ada', const [
        (title: 'One', text: 'Opened offline.'),
      ]);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: _app(
            ReaderPage(
              book: book,
              library: library,
              chapters: await library.contents(book.id),
              start: 0,
              settings: settings,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await settings.update(keepScreenOn: true);
      await tester.pumpAndSettle();
      expect(calls, [true]);
      final route = tester.element(find.byType(ReaderPage));
      final page = showReaderPreferences(route, settings);
      await tester.pumpAndSettle();
      expect(calls, [true, false]);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await page;
      expect(calls, [true, false, true]);
      // Transient focus loss does not release the wake lock; only detached does.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(calls, [true, false, true]);
      for (final state in const [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      denied = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls, [true, false, true, false, true]);
      expect(find.textContaining('No se pudo mantener'), findsOneWidget);
      expect(find.textContaining('private path'), findsNothing);
      expect(settings.keepScreenOn, isTrue);
      await settings.update(size: 24);
      await tester.pumpAndSettle();
      expect(calls, hasLength(5));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls, [true, false, true, false, true, false]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    skip: kIsWeb,
  );
}
