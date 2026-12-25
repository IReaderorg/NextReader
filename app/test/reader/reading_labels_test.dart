import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/listening_preferences.dart';
import 'package:nextreader/design/command_palette.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_appearance_controls.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/features/speech/domain/listening_style.dart';
import 'package:nextreader/features/speech/presentation/listening_appearance.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';

Widget _app(String language, Widget body, {double scale = 1}) => MaterialApp(
  locale: AppStrings.localeFor(language),
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  localeListResolutionCallback: AppStrings.resolve,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: Scaffold(body: body),
);

void main() {
  testWidgets(
    'Spanish infinite scrolling explains the scope and keeps the mode ID',
    (tester) async {
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(
        _app(
          'es',
          SingleChildScrollView(
            child: ReaderNavigationControls(settings: settings),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Infinito'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('Infinito')).semanticsLabel,
        'Desplazamiento continuo por todos los capítulos',
      );
      final sliders = tester.widgetList<Slider>(find.byType(Slider));
      expect(
        sliders.map((control) => control.semanticFormatterCallback?.call(10)),
        containsAllInOrder(['Margen horizontal 10', 'Margen vertical 10']),
      );
      await tester.tap(find.byKey(const Key('reader-mode-infinite')));
      await tester.pumpAndSettle();
      expect(settings.readerOptions.mode, ReadingMode.infinite);
    },
  );

  testWidgets(
    'Spanish privacy preference explains local retention and leaves incognito unchanged',
    (tester) async {
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(
        _app(
          'es',
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPrivacyPreferences(context, settings),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final explanation = find.textContaining(
        'se conservarán las estadísticas anteriores',
      );
      expect(explanation, findsOneWidget);
      await tester.tap(explanation);
      await tester.pumpAndSettle();
      expect(settings.trackReading, isFalse);
      expect(settings.incognito, isFalse);
    },
  );

  testWidgets(
    'Reader presets, paper and fonts are localized without changing stored IDs',
    (tester) async {
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(_app('es', PreferencesSheet(settings: settings)));
      await tester.pumpAndSettle();
      expect(find.text('Ajustes de lectura'), findsOneWidget);
      expect(find.text('Reading Presets'), findsNothing);
      await tester.tap(find.byKey(const Key('reader-preset-comfortable')));
      await tester.pumpAndSettle();
      expect(settings.size, 23);
      expect(settings.readerOptions.margin, 24);
      await tester.tap(find.text('Colores'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Fondo #000000, texto #FFFFFF'), findsOneWidget);
      final gold = find.text('Dorado cálido');
      await tester.scrollUntilVisible(
        gold,
        160,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(gold);
      await tester.pumpAndSettle();
      expect(settings.palette, Palette.gold);
      await tester.tap(find.text('Fuentes'));
      await tester.pumpAndSettle();
      expect(find.text('Fuentes populares'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Rob');
      await tester.pumpAndSettle();
      expect(find.text('Lora'), findsNothing);
      await tester.tap(find.text('Roboto'));
      await tester.pumpAndSettle();
      expect(settings.serif, isFalse);
    },
  );

  testWidgets(
    'Spanish listening options use the same accessible picker. Cancel keeps the old value',
    (tester) async {
      final reader = ReadingPreferences(null);
      final saved = <ListeningStyle>[];
      await tester.pumpWidget(
        _app(
          'es',
          SingleChildScrollView(
            child: ListeningAppearance(
              paper: reader,
              reader: reader,
              options: const ListeningOptions(
                style: ListeningStyle(custom: true),
              ),
              save: (style) async {
                saved.add(style);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Colores personalizados'), findsOneWidget);
      final strings = tester.element(find.byType(ListeningAppearance)).l10n;
      expect(strings.voiceMultiplier(1.5), '1,5×');
      await tester.tap(find.text(strings.currentParagraphHighlight));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Transparente'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '#1234');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, strings.apply),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.text(strings.cancel));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
    },
  );

  testWidgets(
    'Scaled Arabic presets, tabs and shortcut rows fit a narrow display',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          'ar',
          PreferencesSheet(settings: ReadingPreferences(null)),
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('إعدادات القراءة'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byType(PreferencesSheet))),
        TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('الألوان'));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderAppearanceControls), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        _app(
          'ar',
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showKeyboardShortcutsDialog(context),
              child: const Text('Open'),
            ),
          ),
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('فتح لوحة الأوامر'), findsOneWidget);
      expect(find.text('Open Quick Command Palette'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish command search uses localized categories and does not execute unmatched queries',
    (tester) async {
      var count = 0;
      await tester.pumpWidget(
        _app(
          'es',
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showCommandPalette(
                context,
                actions: [
                  CommandAction(
                    title: 'Demo',
                    icon: Icons.menu_book,
                    onSelected: () {
                      count++;
                    },
                  ),
                ],
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Acciones'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'NO RESULT');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(
        find.text('Ningún comando coincide con «NO RESULT».'),
        findsOneWidget,
      );
      expect(count, 0);
      final labels = tester.element(find.byType(TextField)).l10n;
      await tester.tap(find.byTooltip(labels.clear));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'ACCIONES');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(count, 1);
    },
  );
}
