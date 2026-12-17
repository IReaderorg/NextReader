import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets('open an offline sample and return to the shelf', (tester) async {
    await tester.pumpWidget(const NextReader(library: PreviewLibrary()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The Night Ferry').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('The last ferry'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Wild Orchard'), findsOneWidget);
  });
  testWidgets('featured story spans the shelf at desktop widths', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const NextReader(library: PreviewLibrary()));
    await tester.pumpAndSettle();
    final banner = find.ancestor(
      of: find.text('Read story'),
      matching: find.byType(ClipRRect),
    );
    expect(tester.getSize(banner.first).width, 1080);
  });
}
