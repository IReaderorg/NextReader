import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/speech/data/listening_store.dart';
import 'package:omnira/features/speech/domain/listening_preferences.dart';
import 'package:omnira/features/speech/domain/narration_sequence.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/presentation/speech_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show TestSpeech;
import 'sheet_test.dart' show expandedTransport;

class _HeldQueueSpeech extends TestSpeech {
  _HeldQueueSpeech({required super.stream});

  final clear = Completer<void>();

  @override
  Future<void> enqueue(String afterId, Narration? chapter) async {
    await super.enqueue(afterId, chapter);
    if (chapter == null) await clear.future;
  }
}

void main() {
  for (final held in [false, true]) {
    testWidgets(
      held ? 'interrupted queue clear cannot claim speech before Play is sent' : 'interrupted reader start rejoins its confirmed passage and pauses on exit',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final events = StreamController<SpeechState>.broadcast(sync: true);
        addTearDown(events.close);
        final speech = _HeldQueueSpeech(stream: events.stream);
        const chapter = Narration(title: 'First', text: 'One.\nTwo.');
        const other = Narration(title: 'Second', text: 'Other.');
        final sequence = NarrationSequence(speech);
        if (held) await sequence.enable(other.id, (_) async => chapter);
        SharedPreferences.setMockInitialValues({});
        final prefs = ListeningPreferences(LocalListeningStore());
        await prefs.load();
        await prefs.update(pauseOnExit: true);
        final navigation = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(navigatorKey: navigation, home: const SizedBox.shrink()),
        );
        final route = navigation.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => SpeechSheet(
              chapter: chapter,
              listenFrom: 5,
              repository: speech,
              sequence: sequence,
              preferences: prefs,
            ),
          ),
        );
        await tester.pumpAndSettle();
        events.add(
          SpeechState(
            chapterId: other.id,
            phase: held ? SpeechPhase.speaking : SpeechPhase.paused,
          ),
        );
        await tester.pumpAndSettle();
        expect(speech.starts, 0);
        await tester.tap(find.text('Play from here'));
        await tester.pump();
        if (held) {
          expect(speech.queued.last, (other.id, null));
          expect(speech.starts, 0);
        } else {
          expect(speech.starts, 1);
          expect(speech.lastOffset, 5);
        }

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        // The same report can be the old queue advancing or the new start.
        events.add(
          SpeechState(
            chapterId: chapter.id,
            phase: SpeechPhase.speaking,
            offset: 5,
          ),
        );
        if (held) speech.clear.complete();
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(
          expandedTransport('Pause'),
          held ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Play from here'),
          held ? findsOneWidget : findsNothing,
        );
        expect(speech.actions, isEmpty);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await route;
        expect(speech.actions, held ? isEmpty : [SpeechAction.pause]);
        expect(speech.starts, held ? 0 : 1);
      },
    );
  }

  testWidgets('Back cancels an interrupted automatic resume for this player', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = ListeningPreferences(LocalListeningStore());
    await prefs.load();
    await prefs.update(pauseOnExit: true);
    final events = StreamController<SpeechState>.broadcast(sync: true);
    addTearDown(events.close);
    final speech = TestSpeech(stream: events.stream);
    const chapter = Narration(title: 'First', text: 'A.');
    final navigation = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigation, home: const SizedBox.shrink()),
    );
    final route = navigation.currentState!.push<void>(
      MaterialPageRoute(
        builder: (_) => SpeechSheet(
          chapter: chapter,
          repository: speech,
          preferences: prefs,
        ),
      ),
    );
    await tester.pumpAndSettle();
    events.add(
      SpeechState(
        chapterId: chapter.id,
        phase: SpeechPhase.paused,
        resumeOnFocus: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(expandedTransport('Pause'), findsOneWidget);
    expect(speech.actions, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await route;
    expect(speech.actions, [SpeechAction.pause]);
  });

  testWidgets('Back keeps TTS playing in the background by default', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = ListeningPreferences(LocalListeningStore());
    await prefs.load();
    final events = StreamController<SpeechState>.broadcast(sync: true);
    addTearDown(events.close);
    final speech = TestSpeech(stream: events.stream);
    const chapter = Narration(title: 'First', text: 'Keep reading aloud.');
    final navigation = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigation, home: const SizedBox.shrink()),
    );
    final route = navigation.currentState!.push<void>(
      MaterialPageRoute(
        builder: (_) => SpeechSheet(
          chapter: chapter,
          repository: speech,
          preferences: prefs,
        ),
      ),
    );
    await tester.pumpAndSettle();
    events.add(SpeechState(chapterId: chapter.id, phase: SpeechPhase.speaking));
    await tester.pumpAndSettle();
    expect(isListeningPlayerOpen, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await route;
    expect(isListeningPlayerOpen, isFalse);
    expect(speech.actions, isEmpty);
  });

  testWidgets('Back ignores a switch to another book before the next frame', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final events = StreamController<SpeechState>.broadcast(sync: true);
    addTearDown(events.close);
    final speech = TestSpeech(stream: events.stream);
    const opened = Narration(title: 'First', text: 'A.', bookId: 1);
    const other = Narration(title: 'First', text: 'B.', bookId: 2);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final navigator = Navigator.of(tester.element(find.byType(Scaffold)));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => SpeechSheet(
            chapter: opened,
            repository: speech,
            preferences: ListeningPreferences(LocalListeningStore()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    events.add(SpeechState(chapterId: opened.id, phase: SpeechPhase.speaking));
    await tester.pumpAndSettle();
    expect(expandedTransport('Pause'), findsOneWidget);
    events.add(SpeechState(chapterId: other.id, phase: SpeechPhase.speaking));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SpeechSheet), findsNothing);
    expect(speech.actions, isEmpty);
  });

  for (final enabled in [true, false]) {
    testWidgets(
      'Home and closing controls leave active speech playing when pause-on-exit is $enabled',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        SharedPreferences.setMockInitialValues({});
        final preferences = ListeningPreferences(LocalListeningStore());
        await preferences.load();
        await preferences.update(pauseOnExit: enabled, autoNext: true);
        const chapter = Narration(title: 'First', text: 'A.');
        const next = Narration(title: 'Second', text: 'B.');
        final native = StreamController<SpeechState>.broadcast(sync: true);
        addTearDown(native.close);
        final speech = TestSpeech(stream: native.stream);
        final active = SpeechState(
          chapterId: chapter.id,
          phase: SpeechPhase.speaking,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SpeechSheet(
                chapter: chapter,
                repository: speech,
                preferences: preferences,
                loadNextChapter: (offset) async => offset == 1 ? next : null,
              ),
            ),
          ),
        );
        native.add(const SpeechState());
        await tester.pumpAndSettle();
        expect(speech.queued, isEmpty);
        await tester.tap(expandedTransport('Play'));
        await tester.pumpAndSettle();
        native.add(active);
        await tester.pumpAndSettle();
        expect(speech.queued, [(chapter.id, next)]);
        await tester.tap(find.byTooltip('TTS Settings'));
        await tester.pumpAndSettle();
        final toggle = find.text('Auto-next Chapter');
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(preferences.value.autoNext, isFalse);
        expect(speech.queued.last, (chapter.id, null));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(speech.actions, isEmpty);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(speech.actions, isEmpty);
        await preferences.leave(speech, active, matches: true);
        expect(speech.actions, enabled ? [SpeechAction.pause] : isEmpty);
      },
    );
  }
}
