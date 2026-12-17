import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/design/theme.dart';

void main() {
  testWidgets('search and clear on a narrow phone without losing the shelf', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = PreviewLibrary();
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search library'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Inez');
    await tester.pumpAndSettle();
    expect(find.text('Wild Orchard'), findsWidgets);
    expect(find.text('An Atlas of Rain'), findsNothing);
    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.text('An Atlas of Rain'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
  test(
    'controls use the shared UI family and readable colors in every palette',
    () {
      for (final palette in Palette.values) {
        for (final brightness in Brightness.values) {
          final theme = ReaderDesign.theme(palette, brightness);
          final colors = theme.colorScheme;
          if (palette == Palette.system && brightness == Brightness.light) {
            expect(colors.primary, const Color(0xff0057ce));
          }
          expect(theme.textTheme.titleMedium!.fontFamily, 'Roboto');
          for (final pair in [
            (colors.primary, colors.onPrimary),
            (colors.surface, colors.onSurface),
            (colors.surface, colors.onSurfaceVariant),
          ]) {
            final a = pair.$1.computeLuminance() + .05;
            final b = pair.$2.computeLuminance() + .05;
            expect(
              a > b ? a / b : b / a,
              greaterThanOrEqualTo(4.5),
              reason: palette.name,
            );
          }
        }
      }
    },
  );
}
