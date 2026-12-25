import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/features/tracking/presentation/tracking_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../notebook/memory_notebook.dart';
import '../statistics/statistics_fixture.dart';
import '../tracking/tracking_fixture.dart';

void main() {
  Widget localized(Widget child) => MaterialApp(
    locale: const Locale('es'),
    localizationsDelegates: AppStrings.delegates,
    supportedLocales: AppStrings.supportedLocales,
    home: child,
  );

  testWidgets('download notices count chapters and skipped books separately', (
    tester,
  ) async {
    await tester.pumpWidget(localized(const Scaffold()));
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(Scaffold)).l10n;
    expect(
      s.downloadQueuedChapters(1),
      'Se añadió 1 capítulo a la cola de descargas',
    );
    expect(
      s.downloadQueuedChapters(2),
      'Se añadieron 2 capítulos a la cola de descargas',
    );
    expect(
      s.downloadSkippedBooks(1),
      'No se pudo añadir 1 libro a la cola de descargas.',
    );
    expect(
      s.downloadSkippedBooks(3),
      'No se pudieron añadir 3 libros a la cola de descargas.',
    );
    expect(
      s.downloadPendingSelection,
      contains('Reanuda o cancela la selección anterior'),
    );
  });

  testWidgets('clipboard failures use localized copy without device details', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'raw-device-error');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (context) => IconButton(
              onPressed: () => copyText(context, 'User text'),
              icon: const Icon(Icons.copy),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.copy));
    await tester.pumpAndSettle();
    expect(find.text('No se pudo copiar el texto.'), findsOneWidget);
    expect(find.textContaining('raw-device-error'), findsNothing);
  });

  testWidgets(
    'the Reading Hub, account list and note editor read the same Spanish catalog',
    (tester) async {
      await tester.pumpWidget(
        localized(ReadingHub(repository: StatisticsFixture())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Centro de lectura'), findsOneWidget);
      await revealHub(tester, find.text('Diario'));
      expect(find.text('Diario'), findsOneWidget);
      await revealHub(tester, find.text('120 PPM'));
      expect(find.text('120 PPM'), findsOneWidget);
      await revealHub(tester, find.text('Insignias de lectura'));
      expect(find.text('Insignias de lectura'), findsOneWidget);
      expect(find.text('Reading badges'), findsNothing);
      await tester.pumpWidget(
        localized(
          TrackingPage(
            service: TrackingFixture(),
            createBrowser: FakeBrowser.new,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Seguimiento'), findsOneWidget);
      expect(find.text('Conectar una cuenta'), findsNWidgets(5));
      expect(find.text('Connect an account'), findsNothing);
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
