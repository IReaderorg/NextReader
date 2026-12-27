import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/playback_bar.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'playback_test.dart' show TestSpeech;

// The wide transport excludes its duplicate tooltip from semantics.
// Require the same visible label and tooltip on the playback control.
Finder expandedTransport(String label) => find.descendant(
  of: find.byType(PlaybackBar),
  matching: find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is Tooltip && widget.message == label,
      description: 'playback tooltip "$label"',
    ),
    matching: find.text(label),
  ),
);

void main() {
  testWidgets(
    'continuous playback follows the new chapter and keeps pause available',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const first = Narration(title: 'First', text: 'Once');
      const second = Narration(title: 'Second', text: 'Then');
      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final speech = TestSpeech(stream: events.stream);
      final loads = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SpeechSheet(
              chapter: first,
              repository: speech,
              loadNextChapter: (offset) async {
                loads.add(offset);
                return offset == 1 ? second : null;
              },
            ),
          ),
        ),
      );
      events.add(const SpeechState());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('TTS Settings'));
      await tester.pumpAndSettle();
      final toggle = find.text('Auto-next Chapter');
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(loads, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final play = expandedTransport('Play');
      await tester.ensureVisible(play);
      await tester.tap(play);
      await tester.pumpAndSettle();
      expect(speech.queued, [(first.id, second)]);
      events.add(
        SpeechState(
          phase: SpeechPhase.speaking,
          chapterId: second.id,
          title: second.title,
        ),
      );
      await tester.pumpAndSettle();
      expect(loads, [1, 2]);
      expect(find.text('Second'), findsOneWidget);
      await tester.tap(expandedTransport('Pause'));
      await tester.pumpAndSettle();
      expect(speech.actions, [SpeechAction.pause]);
      expect(speech.starts, 1);
    },
  );

  testWidgets(
    'clearing saved narration requires confirmation and keeps playing',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const chapter = Narration(title: 'Spring', text: 'Shadows');
      final speech = TestSpeech(
        stream: Stream.value(
          SpeechState(
            chapterId: chapter.id,
            phase: SpeechPhase.speaking,
            hasPosition: true,
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SpeechSheet(chapter: chapter, repository: speech),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('TTS Settings'));
      await tester.pumpAndSettle();
      final clear = find.text('Clear listening position');
      await tester.ensureVisible(clear);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(speech.actions, isEmpty);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(AlertDialog)).l10n;
      await tester.tap(find.text(labels.clear));
      await tester.pumpAndSettle();
      expect(speech.actions, [SpeechAction.clearResume]);
    },
  );

  testWidgets('opening continuous narration leaves the next chapter on disk', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final loads = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpeechSheet(
            chapter: const Narration(title: 'First', text: 'A short walk'),
            repository: TestSpeech(stream: Stream.value(const SpeechState())),
            loadNextChapter: (offset) async {
              loads.add(offset);
              return null;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('TTS Settings'));
    await tester.pumpAndSettle();
    final toggle = find.text('Auto-next Chapter');
    expect(toggle, findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(toggle.hitTestable(), findsOneWidget);
    expect(loads, isEmpty);
  });

  testWidgets(
    'returning to an active chapter shows pause, including on narrow screens',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(320, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const book = Narration(title: 'A story', text: 'Moonlight');
      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final speech = TestSpeech(stream: events.stream);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SpeechSheet(chapter: book, repository: speech),
            ),
          ),
        ),
      );
      events.add(
        SpeechState(
          phase: SpeechPhase.speaking,
          chapterId: book.id,
          progress: .4,
          canNext: true,
          canPrevious: false,
        ),
      );
      await tester.pump();
      expect(find.byTooltip('Pause'), findsOneWidget);
      await tester.tap(find.byTooltip('TTS Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Pitch'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Next paragraph'));
      await tester.pump();
      expect(speech.actions, [SpeechAction.next]);
      speech.actions.clear();
      await tester.ensureVisible(find.byTooltip('Pause'));
      await tester.tap(find.byTooltip('Pause'));
      await tester.pump();
      expect(speech.actions, [SpeechAction.pause]);
      expect(speech.starts, 0);
      await tester.pumpWidget(const SizedBox.shrink());

      expect(speech.actions, [SpeechAction.pause]);
    },
  );
}
