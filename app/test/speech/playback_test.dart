import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/playback.dart';

class TestSpeech implements SpeechRepository {
  TestSpeech({this.stream = const Stream.empty()});
  final Stream<SpeechState> stream;
  int starts = 0;
  int? lastOffset;
  final seeks = <(String, int)>[];

  @override
  Future<bool> seekTo(String id, int offset) async {
    seeks.add((id, offset));
    return true;
  }

  bool acceptSwitch = true;
  final switches = <(String, Narration)>[];

  @override
  Future<bool> switchChapter(String afterId, Narration chapter) async {
    switches.add((afterId, chapter));
    return acceptSwitch;
  }

  final queued = <(String, Narration?)>[];

  @override
  Future<void> enqueue(String afterId, Narration? chapter) async {
    queued.add((afterId, chapter));
  }

  final List<SpeechAction> actions = [];

  @override
  Stream<SpeechState> get changes => stream;

  @override
  Future<void> play(Narration chapter, {int? offset}) async {
    lastOffset = offset;
    starts++;
  }

  @override
  Future<void> command(SpeechAction action) async {
    actions.add(action);
  }

  @override
  Future<void> configure({
    double? rate,
    double? pitch,
    String? voice,
    int? minutes,
  }) async {}
}

void main() {
  test('empty speech is rejected before dispatch, re-opening resumes only the matching chapter', () async {
    final repository = TestSpeech();
    final toggle = ToggleNarration(repository);
    const target = Narration(title: 'Spring', text: 'Before dawn');
    final active = SpeechState(chapterId: target.id, phase: SpeechPhase.paused);
    await toggle(target, active);
    expect(repository.actions, [SpeechAction.resume]);
    expect(repository.starts, 0);
    await toggle(const Narration(title: 'Spring', text: 'After dusk'), active);
    expect(repository.starts, 1);
    await expectLater(
      toggle(const Narration(title: '', text: ' '), active),
      throwsArgumentError,
    );
    expect(repository.starts, 1);
  });
}
