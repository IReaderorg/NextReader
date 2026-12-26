import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/speech_feed.dart';
import 'package:nextreader/features/speech/domain/narration_sequence.dart';
import 'package:nextreader/features/speech/presentation/sleep_timer.dart';

import 'playback_test.dart' show TestSpeech;

void main() {
  test('an old idle event cannot erase the just-started queue', () async {
    final native = StreamController<SpeechState>.broadcast(sync: true);
    final feed = SpeechFeed(native.stream);
    final view = feed.changes.listen((_) {});
    native.add(const SpeechState());
    final repository = TestSpeech(stream: feed.changes);
    final sequence = NarrationSequence(
      repository,
      transitions: feed.transitions,
    );
    const after = Narration(title: 'Second', text: 'Two');
    await sequence.enable('first', (_) async => after);
    await pumpEventQueue();
    expect(repository.queued, [('first', after)]);
    native.add(
      const SpeechState(chapterId: 'first', phase: SpeechPhase.speaking),
    );
    await pumpEventQueue();
    expect(sequence.latest?.chapterId, 'first');
    await sequence.disable();
    await view.cancel();
    await native.close();
  });

  testWidgets(
    'shows the native countdown, supports custom limits and cancels the timer',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final choices = <int>[];
      var now = DateTime.utc(2026);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SleepTimerTile(
              minutes: 10,
              deadline: now.add(const Duration(seconds: 61)),
              now: () => now,
              onChanged: choices.add,
            ),
          ),
        ),
      );
      expect(find.text('1:01'), findsOneWidget);
      now = now.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('0:59'), findsOneWidget);
      await tester.tap(find.text('Sleep Timer'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '121');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), '17');
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(choices, [17]);
      await tester.tap(find.text('Sleep Timer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();
      expect(choices, [17, 0]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
