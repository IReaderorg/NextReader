import '../../library/domain/library.dart';
import 'speech_server.dart';

enum SpeechPhase { idle, preparing, speaking, paused, failed }

enum SpeechAction { start, pause, resume, stop, previous, next, clearResume }

/// Signed chapter offset from the opened reader. Zero is the displayed chapter.
typedef NarrationLoader = Future<Narration?> Function(int offset);

class Narration {
  const Narration({
    required this.title,
    required this.text,
    this.bookId,
    this.chapterIndex,
    this.remember = true,
    this.server,
  });

  factory Narration.forChapter(
    Book book,
    int index,
    Chapter part, {
    required bool remember,
  }) => Narration(
    title: '${book.title} · ${part.title}',
    text: part.text,
    bookId: book.id,
    chapterIndex: index,
    remember: remember,
  );

  final int? bookId, chapterIndex;
  final bool remember;
  final SpeechServer? server;

  Narration using(SpeechServer destination) => Narration(
    title: title,
    text: text,
    bookId: bookId,
    chapterIndex: chapterIndex,
    remember: remember,
    server: destination,
  );

  final String title;
  final String text;

  // A transient playback token, never a durable bookmark or authorization.
  // Distinguish repeated text without putting library IDs on the wire.
  String get id =>
      '${Object.hash(bookId, chapterIndex, remember, title)}:'
      '${text.length}:${Object.hash(text, chapterIndex, remember, bookId)}';
}

class SpeechState {
  const SpeechState({
    this.chapterId,
    this.phase = SpeechPhase.idle,
    this.progress = 0,
    this.offset,
    this.sleepDeadline,
    this.voice = '',
    this.engine = '',
    this.online = false,
    this.voices = const {},
    this.rate = 1,
    this.pitch = 1,
    this.canNext = false,
    this.hasPosition = false,
    this.canPrevious = false,
    this.minutes = 0,
    this.error,
    this.serverIssue,
    this.title = '',
  });

  final String? chapterId;
  final SpeechPhase phase;
  final double progress;
  final int? offset;
  final DateTime? sleepDeadline;
  final String voice;
  final String engine;
  final bool online;
  final String title;
  final Map<String, String> voices;
  final double rate;
  final double pitch;
  final bool canNext;
  final bool hasPosition;
  final bool canPrevious;
  final int minutes;
  final String? error;
  final SpeechIssue? serverIssue;

  SpeechAction actionFor(Narration chapter, {bool continued = false}) {
    if (!continued && chapterId != chapter.id) return SpeechAction.start;
    return switch (phase) {
      SpeechPhase.speaking || SpeechPhase.preparing => SpeechAction.pause,
      SpeechPhase.paused => SpeechAction.resume,
      SpeechPhase.idle || SpeechPhase.failed => SpeechAction.start,
    };
  }
}
