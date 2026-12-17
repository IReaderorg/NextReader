enum SpeechPhase { idle, preparing, speaking, paused, failed }

enum SpeechAction { start, pause, resume, stop }

class Narration {
  const Narration({required this.title, required this.text});

  final String title;
  final String text;

  // Local to this running player. Never persist this transient identity.
  String get id => '${title.hashCode}:${text.length}:${text.hashCode}';
}

class SpeechState {
  const SpeechState({
    this.chapterId,
    this.phase = SpeechPhase.idle,
    this.progress = 0,
    this.voice = '',
    this.voices = const {},
    this.rate = 1,
    this.minutes = 0,
    this.error,
    this.title = '',
  });

  final String? chapterId;
  final SpeechPhase phase;
  final double progress;
  final String voice;
  final String title;
  final Map<String, String> voices;
  final double rate;
  final int minutes;
  final String? error;

  SpeechAction actionFor(Narration chapter) {
    if (chapterId != chapter.id) return SpeechAction.start;
    return switch (phase) {
      SpeechPhase.speaking || SpeechPhase.preparing => SpeechAction.pause,
      SpeechPhase.paused => SpeechAction.resume,
      SpeechPhase.idle || SpeechPhase.failed => SpeechAction.start,
    };
  }
}
