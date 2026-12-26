import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/more/presentation/more_page.dart';
import 'package:nextreader/features/tracking/presentation/tracking_page.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets(
    'book tracking opens the selected title and More opens accounts only',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final library = PreviewLibrary(empty: true);
      final book = await library.importBook();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text(book.title).first);
      await tester.pumpAndSettle();
      final trackingAction = find.byTooltip('Tracking');
      expect(trackingAction, findsOneWidget);
      await tester.ensureVisible(trackingAction);
      await tester.pumpAndSettle();
      await tester.tap(trackingAction);
      await tester.pumpAndSettle();
      final tracking = find.byType(TrackingPage);
      expect(tracking, findsOneWidget);
      final selected = tester.widget<TrackingPage>(tracking).book;
      expect(selected?.id, book.id);
      expect(selected?.title, book.title);
      expect(selected?.chapterCount, book.count);
      expect(selected?.chapter, 0);
      expect(find.text('AniList'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('More').first);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Tracking'),
        200,
        scrollable: find.descendant(
          of: find.byType(MorePage),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tracking').hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<TrackingPage>(tracking).book, isNull);
      expect(find.text('Kitsu'), findsOneWidget);
    },
  );
}
