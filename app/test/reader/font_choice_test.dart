import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/domain/reader_fonts.dart';
import 'package:nextreader/features/reader/presentation/reader_font_choice.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Files implements ReaderFontRepository {
  ReaderFont face = ReaderFont.restore({
    'digest': '1' * 64,
    'size': 42,
    'name': 'Local family',
  })!;
  final gate = Completer<void>();
  bool broken = false;
  int picked = 0;
  ReaderFont? retained;
  @override
  Future<ReaderFont?> importFont() async {
    picked++;
    await gate.future;
    return face;
  }

  @override
  Future<void> activate(ReaderFont selected, {bool Function()? current}) async {
    if (broken) throw const ReaderFontFailure();
    expect(selected.digest, face.digest);
  }

  @override
  Future<void> collect(ReaderFont? selected) async => retained = selected;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('offline UI fonts preserve the chosen prose face and exclude partial CJK from books', () async {
    final settings = ReadingPreferences(
      null,
      fontRepository: _Files()..gate.complete(),
    );
    final theme = ReaderDesign.theme(settings.palette, Brightness.light);
    const prose = [
      'NotoNaskhArabic',
      'NextReader UI Bengali',
      'NextReader UI Devanagari',
      'NextReader UI Malayalam',
      'NextReader UI Tamil',
      'NextReader UI Sinhala',
      'NextReader UI Thai',
    ];
    const regional = [
      'NextReader UI JP',
      'NextReader UI KR',
      'NextReader UI SC',
      'NextReader UI TC',
    ];
    expect(theme.textTheme.bodyMedium!.fontFamily, 'Roboto');
    for (final style in [
      theme.textTheme.bodyMedium!,
      theme.primaryTextTheme.titleLarge!,
      theme.appBarTheme.titleTextStyle!,
    ]) {
      expect(style.fontFamilyFallback, [prose.first, regional.first]);
    }
    // The English fallback and keyboard hints use arrows and a star from JP.
    for (final locale in AppStrings.supportedLocales) {
      final ui = ReaderDesign.uiFallback(locale);
      expect(ui.first, prose.first);
      expect(ui, contains(regional.first));
      expect(ui.length, lessThanOrEqualTo(4));
    }
    expect(
      ReaderDesign.uiFallback(const Locale('ml')),
      containsAll(prose.sublist(3, 5)),
    );
    expect(settings.prose.fontFamily, 'Lora');
    expect(settings.prose.fontFamilyFallback, prose);
    await settings.fonts!.choose();
    final merged = theme.textTheme.bodyMedium!.merge(settings.prose);
    expect(merged.fontFamily, settings.fonts!.active!.family);
    expect(merged.fontFamilyFallback, prose);
    final font = FontLoader(prose.first)
      ..addFont(rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'));
    await font.load();
    for (final family in [...prose.skip(1), ...regional]) {
      final asset = family.replaceAll(' ', '');
      await (FontLoader(
        family,
      )..addFont(rootBundle.load('assets/fonts/$asset.ttf'))).load();
    }
  });

  testWidgets(
    'a bundled font needs confirmation before the current import is removed',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final files = _Files()..gate.complete();
      final settings = ReadingPreferences(store, fontRepository: files);
      final fonts = settings.fonts!;
      await fonts.choose();
      final first = files.face;
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(body: PreferencesSheet(settings: settings)),
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(PreferencesSheet)).l10n;
      await tester.ensureVisible(find.text(strings.readerFonts));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.readerFonts));
      await tester.pumpAndSettle();
      final builtin = find.text('Roboto');

      Future<void> start() async {
        await tester.scrollUntilVisible(
          builtin,
          100,
          scrollable: find
              .descendant(
                of: find.byKey(const PageStorageKey(('reader-settings', 3))),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(builtin);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        expect(
          find.descendant(of: dialog, matching: find.text(files.face.name)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('Roboto')),
          findsOneWidget,
        );
      }

      await start();
      await tester.tap(find.text(strings.cancel));
      await tester.pumpAndSettle();
      expect(files.retained, same(first));
      expect(fonts.active, same(first));
      expect(settings.serif, isTrue);
      final cached = ReadingPreferences(store, fontRepository: files);
      await tester.pumpAndSettle();
      expect(cached.fonts?.active?.digest, first.digest);

      // Changing the selected import invalidates the first confirmation.
      await start();
      final second = files.face = ReaderFont.restore({
        'digest': '2' * 64,
        'size': 43,
        'name': 'New family',
      })!;
      await fonts.choose();
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.delete));
      await tester.pumpAndSettle();
      expect(files.retained, same(second));
      expect(fonts.active, same(second));
      expect(settings.serif, isTrue);

      await start();
      await tester.tap(find.text(strings.delete));
      await tester.pumpAndSettle();
      expect(files.retained, isNull);
      expect(fonts.selected, isNull);
      final style = ReaderDesign.theme(
        settings.palette,
        Brightness.light,
      ).textTheme.bodyLarge!;
      expect(style.merge(settings.prose).fontFamily, 'Roboto');
      final reopened = ReadingPreferences(store, fontRepository: files);
      expect(reopened.fonts?.selected, isNull);
      expect(reopened.serif, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pending imports and active fonts take precedence', (
    tester,
  ) async {
    final files = _Files();
    final settings = ReadingPreferences(null, fontRepository: files);
    final fonts = settings.fonts!;
    final first = files.face;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PreferencesSheet(settings: settings)),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(PreferencesSheet)).l10n;
    await tester.tap(find.text(strings.readerFonts));
    await tester.pumpAndSettle();
    final importing = fonts.choose();
    await tester.pump();
    final tile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Roboto'),
    );
    expect(tile.enabled, isFalse);
    expect(tile.onTap, isNull);
    files.gate.complete();
    await importing;
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.reader));
    await tester.pumpAndSettle();
    final standard = find.byKey(const Key('reader-preset-standard'));
    final selected = find.descendant(
      of: standard,
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(selected, findsNothing);
    await tester.tap(standard);
    await tester.pumpAndSettle();
    expect(selected, findsNothing);
    expect(files.retained, same(first));
    expect(fonts.active, same(first));
  });

  testWidgets('a failed removal retains the face and hides private errors', (
    tester,
  ) async {
    final files = _Files()..gate.complete();
    final fonts = ReaderFonts(
      files: files,
      persist: (value) async {
        if (value == null) throw StateError('sensitive-fixture');
      },
      record: null,
      changed: () {},
    );
    await fonts.choose();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(body: ReaderFontChoice(fonts: fonts)),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(ReaderFontChoice)).l10n;
    await tester.tap(find.byTooltip(strings.deleteFont));
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.delete));
    await tester.pumpAndSettle();
    expect(
      find.text('No se pudo completar la eliminación de esta fuente.'),
      findsOneWidget,
    );
    expect(find.textContaining('sensitive-fixture'), findsNothing);
    expect(files.retained, same(files.face));
    expect(fonts.active, same(files.face));
  });

  testWidgets('font format and size use the current language', (tester) async {
    final fonts = ReaderFonts(
      files: _Files(),
      persist: (_) async {},
      record: null,
      changed: () {},
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(body: ReaderFontChoice(fonts: fonts)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('TTF u OTF de hasta 16 MiB'), findsOneWidget);
  });

  testWidgets(
    'local face activation, relaunch, fallback and removal share one typography control',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final files = _Files();
      ReadingPreferences preferences() =>
          ReadingPreferences(store, fontRepository: files);
      final initial = preferences();
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<void> mount(ReadingPreferences preferences) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: SingleChildScrollView(
                    child: ListenableBuilder(
                      listenable: preferences,
                      builder: (context, _) => preferences.typeControls,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount(initial);
      final preview = ReadingPreferences.preview(initial);
      expect(preview.fonts, same(initial.fonts));
      await preview.update(size: 22);
      expect(preview.size, 22);
      expect(initial.size, 18);
      final pick = find.byKey(const Key('reader-font-import'));
      expect(initial.prose.fontFamily, 'Lora');
      await tester.ensureVisible(pick);
      await tester.tap(pick);
      await tester.pump();
      expect(initial.fonts?.busy, isTrue);
      expect(initial.prose.fontFamily, 'Lora');
      expect(files.picked, 1);
      files.gate.complete();
      await tester.pumpAndSettle();
      expect(initial.prose.fontFamily, files.face.family);
      expect(preview.prose.fontFamily, files.face.family);
      expect(find.text('Local family'), findsOneWidget);
      expect(files.retained, files.face);
      final reopened = preferences();
      await mount(reopened);
      expect(reopened.prose.fontFamily, files.face.family);

      files.broken = true;
      final damaged = preferences();
      await mount(damaged);
      expect(damaged.prose.fontFamily, 'Lora');
      expect(find.textContaining('Local family'), findsOneWidget);
      final remove = find.byTooltip('Delete Font');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(files.retained, files.face);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(files.retained, isNull);
      expect(preferences().fonts?.selected, isNull);
      expect(damaged.prose.fontFamily, 'Lora');
      expect(tester.takeException(), isNull);
    },
  );
}
