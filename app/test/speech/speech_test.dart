import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

void main() {
  test('current chapter identity controls resume, not its title alone', () {
    const chapter = Narration(title: 'Morning', text: 'The lake was calm.');
    const another = Narration(title: 'Morning', text: 'A storm arrived.');
    final listening = SpeechState(
      chapterId: chapter.id,
      phase: SpeechPhase.speaking,
    );
    expect(listening.actionFor(chapter), SpeechAction.pause);
    expect(listening.actionFor(another), SpeechAction.start);
    expect(const SpeechState().actionFor(chapter), SpeechAction.start);
    final paused = SpeechState(
      chapterId: chapter.id,
      phase: SpeechPhase.paused,
    );
    expect(paused.actionFor(chapter), SpeechAction.resume);
  });
}
