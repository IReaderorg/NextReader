import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/narration_sequence.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart'
    show SpeechSheet;

import 'playback_test.dart' show TestSpeech;

void main() {
  const before = Narration(title: 'Before', text: 'Earlier.');
  const opened = Narration(title: 'Opened', text: 'Now.');
  const next = Narration(title: 'After', text: 'Later.');
  const last = Narration(title: 'End', text: 'Finally.');
  final chapters = {-1: before, 0: opened, 1: next, 2: last};
  final active = SpeechState(
    chapterId: opened.id,
    phase: SpeechPhase.paused,
    title: opened.title,
  );
  late StreamController<SpeechState> events;
  late TestSpeech speech;
  late NarrationSequence sequence;
  late List<int> loads;
  Future<Narration?> load(int offset) async {
    loads.add(offset);
    return chapters[offset];
  }

  setUp(() {
    events = StreamController<SpeechState>.broadcast(sync: true);
    speech = TestSpeech(stream: events.stream);
    sequence = NarrationSequence(speech);
    loads = [];
  });
  tearDown(() async {
    await sequence.disable();
    await events.close();
  });

  test(
    'manual and automatic switches retain the same signed chapter origin',
    () async {
      await sequence.enable(opened.id, load, current: active);
      expect(loads, [1]);
      final switched = await sequence.jump(
        origin: opened.id,
        after: opened.id,
        direction: -1,
        load: load,
        available: chapters.containsKey,
        automatic: true,
        active: () => true,
      );
      await pumpEventQueue();
      expect(switched, isTrue);
      expect(speech.switches, [(opened.id, before)]);
      expect(sequence.owns(opened.id, before.id), isTrue);
      expect(sequence.offsetFor(opened.id, before.id), -1);
      expect(speech.queued.last, (before.id, opened));
      events.add(
        SpeechState(chapterId: opened.id, phase: SpeechPhase.speaking),
      );
      await pumpEventQueue();
      expect(loads, [1, -1, 0, 1]);
      events.add(SpeechState(chapterId: next.id, phase: SpeechPhase.speaking));
      await pumpEventQueue();
      expect(sequence.offsetFor(opened.id, next.id), 1);
      expect(sequence.offsetFor(next.id, next.id), 0);
      expect(speech.queued.last, (next.id, last));
      await sequence.jump(
        origin: opened.id,
        after: next.id,
        direction: 1,
        load: load,
        available: chapters.containsKey,
        automatic: false,
        active: () => true,
      );
      expect(sequence.offsetFor(opened.id, last.id), 2);
      expect(loads.last, 2);
      expect(speech.actions, isEmpty);
    },
  );

  test('a drawer jump skips unavailable siblings without exposing speculative text', () async {
    await sequence.enable(opened.id, load, current: active);
    expect(sequence.playing(opened.id), isNull);
    expect(
      await sequence.jump(
        origin: opened.id,
        after: opened.id,
        direction: 2,
        load: load,
        available: chapters.containsKey,
        automatic: false,
        active: () => true,
      ),
      isTrue,
    );
    expect(loads, [1, 2]);
    expect(sequence.playing(last.id), same(last));
    expect(sequence.playing(next.id), isNull);
    expect(sequence.offsetFor(opened.id, last.id), 2);
    await sequence.disable();
    expect(sequence.playing(last.id), isNull);
  });

  test('failed, cancelled or stale jumps leave playback untouched', () async {
    Future<bool> jump({
      NarrationLoader? loader,
      bool allowed = true,
      bool mounted = true,
    }) => sequence.jump(
      origin: opened.id,
      after: opened.id,
      direction: 1,
      load: loader ?? load,
      available: (_) => allowed,
      automatic: false,
      active: () => mounted,
    );
    expect(await jump(allowed: false), isFalse);
    expect(loads, isEmpty);
    expect(await jump(loader: (_) async => null), isFalse);
    expect(await jump(loader: (_) async => opened), isFalse);
    expect(
      await jump(loader: (_) async => throw StateError('Unavailable')),
      isFalse,
    );
    expect(await jump(mounted: false), isFalse);
    final delayed = Completer<Narration?>();
    final pending = jump(loader: (_) => delayed.future);
    await sequence.disable();
    delayed.complete(next);
    expect(await pending, isFalse);
    expect(speech.switches, isEmpty);
    speech.acceptSwitch = false;
    expect(await jump(), isFalse);
    expect(sequence.owns(opened.id, next.id), isFalse);
    expect(speech.actions, isEmpty);
    expect(speech.starts, 0);
  });

  testWidgets(
    'chapter buttons are lazy and preserve pause while moving backward',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SpeechSheet(
              chapter: opened,
              repository: speech,
              sequence: sequence,
              chapterAvailable: chapters.containsKey,
              loadNextChapter: load,
            ),
          ),
        ),
      );
      events.add(active);
      await tester.pumpAndSettle();
      expect(loads, isEmpty);
      expect(tester.takeException(), isNull);
      expect(
        tester.getCenter(find.byTooltip('Previous chapter')).dy,
        closeTo(tester.getCenter(find.byTooltip('Next chapter')).dy, 0.01),
      );
      await tester.tap(find.byTooltip('Previous chapter'));
      await tester.pumpAndSettle();
      expect(loads, [-1]);
      events.add(
        SpeechState(
          chapterId: before.id,
          phase: SpeechPhase.paused,
          title: before.title,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Resume'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.fast_rewind_rounded),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      expect(loads, [-1, 0]);
      expect(speech.switches, [(opened.id, before), (before.id, opened)]);
    },
  );
}
