import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/features/tracking/domain/manage_tracking.dart';
import 'package:nextreader/features/tracking/presentation/tracking_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../notebook/memory_notebook.dart';
import '../statistics/statistics_fixture.dart';
import '../tracking/manage_tracking_test.dart' show Memory, FakeApi;
import '../tracking/tracking_page_test.dart' show FakeSignIn;

void main() {
  Widget localized(Widget child) => MaterialApp(
    locale: const Locale('es'),
    localizationsDelegates: AppStrings.delegates,
    supportedLocales: AppStrings.supportedLocales,
    home: child,
  );

  testWidgets(
    'the Reading Hub, account list and note editor read the same Spanish catalog',
    (tester) async {
      await tester.pumpWidget(
        localized(ReadingHub(repository: StatisticsFixture())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Centro de lectura'), findsOneWidget);
      expect(find.text('Diario'), findsOneWidget);
      expect(find.text('120 PPM'), findsOneWidget);
      await tester.pumpWidget(
        localized(
          TrackingPage(
            manage: ManageTracking(Memory(), (_, _) => FakeApi()),
            createSignIn: FakeSignIn.new,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Seguimiento'), findsOneWidget);
      await tester.pumpWidget(
        localized(
          Scaffold(
            body: NotebookBody(
              notebook: MemoryNotebook(),
              bookId: 4,
              index: 1,
              text: 'Capítulo',
              original: 'Capítulo',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      tester.widget<ChapterBody>(find.byType(ChapterBody)).onAnnotate!(
        const TextRange(start: 0, end: 8),
      );
      await tester.pumpAndSettle();
      expect(find.text('Notas (opcional)'), findsOneWidget);
    },
  );
}
