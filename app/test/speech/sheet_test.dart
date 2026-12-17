import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';

import 'playback_test.dart' show TestSpeech;

void main() {
  testWidgets(
    'returning to an active chapter shows pause, including on narrow screens',
    (tester) async {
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
      expect(find.text('Pitch'), findsOneWidget);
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
