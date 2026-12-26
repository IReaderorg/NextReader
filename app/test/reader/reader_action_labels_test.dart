import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';
import 'reader_controls.dart';

void main() {
  testWidgets('Spanish chapter menu adds a note for the selected range', (
    tester,
  ) async {
    TextRange? requested;
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: ChapterBody(
            text: 'Start and end',
            onAnnotate: (range) => requested = range,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final editable = find.byType(EditableText);
    final state = tester.state<EditableTextState>(editable);
    final select = tester.widget<SelectableText>(find.byType(SelectableText));
    tester.widget<EditableText>(editable).controller.selection =
        const TextSelection(baseOffset: 9, extentOffset: 6);
    await tester.pump();
    final toolbar = select.contextMenuBuilder!(
      state.context,
      state,
    ) as AdaptiveTextSelectionToolbar;
    final items = toolbar.buttonItems!;
    expect(items.any((item) => item.label == 'Add note'), isFalse);
    items.singleWhere((item) => item.label == 'Añadir nota').onPressed!();
    expect(requested, const TextRange(start: 6, end: 9));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Spanish reader actions preserve bookmark switches and report a rejected clipboard without sharing diagnostics',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Demo', 'Fixture', [
        (title: 'First', text: 'Example.'),
        (title: 'Last', text: 'End.'),
      ]);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final chapters = await library.contents(book.id);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var attempts = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          attempts++;
          throw PlatformException(
            code: 'clipboard',
            message: 'private-clipboard',
          );
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: localizedFeature(
            ReaderPage(
              book: book,
              library: library,
              chapters: chapters,
              settings: settings,
              start: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ReaderPage)).l10n;
      expect(
        find.descendant(
          of: find.byType(ReaderNavigationBar),
          matching: find.bySemanticsLabel(RegExp('Capítulo 1 de 2')),
        ),
        findsOneWidget,
      );
      await tapVisible(tester, find.byTooltip('Marcar capítulo'));
      expect(find.byTooltip('Quitar marcador'), findsOneWidget);
      expect((await library.contents(book.id)).first.bookmarked, isTrue);
      expect(find.byTooltip('Buscar en el capítulo'), findsOneWidget);
      await openReaderOverflow(tester);
      expect(find.text(s.readingFlowSearchResults), findsOneWidget);
      expect(find.text(s.bookNotes), findsOneWidget);
      await tapReaderAction(tester, 'Compartir capítulo');
      expect(attempts, 1);
      expect(find.text(s.copyFailed), findsOneWidget);
      expect(find.textContaining('private-clipboard'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
