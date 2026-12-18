import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/more/presentation/diagnostics_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets(
    'DiagnosticsPage shows live library metrics and copies sanitized report',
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

      final library = PreviewLibrary();
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DiagnosticsPage(library: library),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Diagnostics'), findsOneWidget);
      expect(find.text('Library health'), findsOneWidget);
      expect(find.text('External WASM sources'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Copy diagnostic report'), 200);
      await tester.tap(find.text('Copy diagnostic report'));
      await tester.pumpAndSettle();

      expect(copied, isNotNull);
      expect(copied, contains('NextReader Diagnostics'));
      expect(copied, contains('Books:'));
      expect(copied, contains('WASM Sources:'));
      expect(copied, contains('App Lock:'));
    },
  );
}
