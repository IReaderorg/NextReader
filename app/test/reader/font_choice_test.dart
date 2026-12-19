import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/domain/reader_fonts.dart';
import 'package:nextreader/features/reader/presentation/reader_font_choice.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Files implements ReaderFontRepository {
  final face = ReaderFont.restore({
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
  Future<void> activate(ReaderFont selected) async {
    if (broken) throw const ReaderFontFailure();
    expect(selected.digest, face.digest);
  }

  @override
  Future<void> collect(ReaderFont? selected) async => retained = selected;
}

void main() {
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
      await preview.update(size: 18);
      expect(preview.size, 18);
      expect(initial.size, 20);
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
