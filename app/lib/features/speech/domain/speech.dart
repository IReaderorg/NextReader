import 'dart:typed_data';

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
    this.bookTitle,
    this.chapterTitle,
    this.cover,
    this.bookId,
    this.chapterIndex,
    this.remember = true,
    this.server,
    this.translated = false,
  });

  factory Narration.forChapter(
    Book book,
    int index,
    Chapter part, {
    required bool remember,
    bool translated = false,
    Uint8List? cover,
  }) => Narration(
    title: '${book.title} · ${part.title}',
    text: part.text,
    bookTitle: remember ? book.title : null,
    chapterTitle: remember ? part.title : null,
    cover: remember ? cover : null,
    bookId: book.id,
    chapterIndex: index,
    remember: remember,
    translated: translated,
  );

  final int? bookId, chapterIndex;
  bool get scoped => remember && bookId != null && chapterIndex != null;

  final bool remember;
  // Only for reconnecting the controls to an accepted text variant. Keep
  // positions and platform identity bound to the exact spoken text.
  final bool translated;
  final SpeechServer? server;
  final String? bookTitle;
  final String? chapterTitle;
  final Uint8List? cover;

  Narration using(SpeechServer destination) => Narration(
    title: title,
    text: text,
    bookTitle: bookTitle,
    chapterTitle: chapterTitle,
    cover: cover,
    bookId: bookId,
    chapterIndex: chapterIndex,
    remember: remember,
    server: destination,
    translated: translated,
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
    this.mergedEnd,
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
    this.resumeOnFocus = false,
    this.minutes = 0,
    this.error,
    this.serverIssue,
    this.title = '',
  });

  final String? chapterId;
  final SpeechPhase phase;
  final double progress;
  final int? offset;

  /// Exclusive UTF-16 end of a multi-paragraph clip without word timings.
  final int? mergedEnd;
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
  final bool resumeOnFocus;
  final int minutes;
  final String? error;
  final SpeechIssue? serverIssue;

  // A transient interruption suspends sound while the session still intends
  // to resume. Both the Pause button and Pause on Exit can cancel that intent.
  bool get playWhenReady => switch (phase) {
    SpeechPhase.speaking || SpeechPhase.preparing => true,
    SpeechPhase.paused => resumeOnFocus,
    SpeechPhase.idle || SpeechPhase.failed => false,
  };

  SpeechAction actionFor(Narration chapter, {bool continued = false}) {
    if (!continued && chapterId != chapter.id) return SpeechAction.start;
    if (playWhenReady) return SpeechAction.pause;
    return phase == SpeechPhase.paused
        ? SpeechAction.resume
        : SpeechAction.start;
  }
}
