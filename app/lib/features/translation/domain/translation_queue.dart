import 'dart:async';

import 'saved_translation.dart';
import 'translation_job.dart';
import 'translation_settings.dart';

enum TranslationTaskStatus { queued, running, completed, failed, cancelled }

final class TranslationTask {
  TranslationTask({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.text,
    required this.useGlossary,
    this.status = TranslationTaskStatus.queued,
    this.done = 0,
    this.total = 0,
    this.issue,
  });

  final int id;
  final int bookId;
  final int chapterIndex;
  final String title;
  final String text;
  final bool useGlossary;
  TranslationTaskStatus status;
  int done;
  int total;
  TranslationIssue? issue;

  bool get isActive =>
      status == TranslationTaskStatus.queued ||
      status == TranslationTaskStatus.running;
}

/// Bounded sequential background translation worker that persists each completed
/// chapter directly to [SavedTranslationRepository].
final class TranslationQueue {
  TranslationQueue({
    required this.settingsRepository,
    required this.savedRepository,
    required this.provider,
    required this.prepare,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final TranslationRepository settingsRepository;
  final SavedTranslationRepository savedRepository;
  final TranslationProvider provider;
  final PrepareTranslation prepare;
  final DateTime Function() _now;

  final _tasks = <TranslationTask>[];
  final _keys = <int, String>{};
  final _changes = StreamController<void>.broadcast();
  final _savedBooks = StreamController<int>.broadcast();
  int _nextId = 1;
  bool _paused = false;
  bool _running = false;
  TranslationJob? _activeJob;
  int? _activeTaskId;

  Stream<void> get changes => _changes.stream;

  /// Only successful writes invalidate saved chapter summaries.
  Stream<int> get savedBooks => _savedBooks.stream;
  List<TranslationTask> get tasks => List.unmodifiable(_tasks);
  bool get paused => _paused;
  int get pendingCount => _tasks.where((t) => t.isActive).length;

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Adds a chapter to the background queue (deduplicating active tasks for the
  /// same book & chapter). Returns the task ID.
  int enqueue({
    required int bookId,
    required int chapterIndex,
    required String title,
    required String text,
    bool useGlossary = true,
    String apiKey = '',
  }) {
    for (final existing in _tasks) {
      if (existing.bookId == bookId &&
          existing.chapterIndex == chapterIndex &&
          existing.isActive) {
        return existing.id;
      }
    }
    final id = _nextId++;
    _tasks.add(
      TranslationTask(
        id: id,
        bookId: bookId,
        chapterIndex: chapterIndex,
        title: title,
        text: text,
        useGlossary: useGlossary,
      ),
    );
    if (apiKey.isNotEmpty) _keys[id] = apiKey;
    _emit();
    unawaited(_drain());
    return id;
  }

  void pause() {
    if (_paused) return;
    _paused = true;
    _activeJob?.cancel();
    _emit();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    _emit();
    unawaited(_drain());
  }

  void cancel(int id) {
    final task = _find(id);
    if (task == null) return;
    if (task.status == TranslationTaskStatus.running && _activeTaskId == id) {
      task.status = TranslationTaskStatus.cancelled;
      _activeJob?.cancel();
    } else if (task.status == TranslationTaskStatus.queued) {
      task.status = TranslationTaskStatus.cancelled;
    }
    _keys.remove(id);
    _emit();
  }

  void retry(int id) {
    final task = _find(id);
    if (task == null || task.isActive) return;
    task
      ..status = TranslationTaskStatus.queued
      ..done = 0
      ..total = 0
      ..issue = null;
    _emit();
    if (!_paused) unawaited(_drain());
  }

  void clearFinished() {
    _tasks.removeWhere((t) => !t.isActive);
    _emit();
  }

  TranslationTask? _find(int id) {
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  Future<void> _drain() async {
    if (_running || _paused) return;
    _running = true;
    try {
      while (!_paused) {
        TranslationTask? next;
        for (final task in _tasks) {
          if (task.status == TranslationTaskStatus.queued) {
            next = task;
            break;
          }
        }
        if (next == null) break;
        await _execute(next);
      }
    } finally {
      _running = false;
      _activeJob = null;
      _activeTaskId = null;
      _emit();
    }
  }

  Future<void> _execute(TranslationTask task) async {
    task
      ..status = TranslationTaskStatus.running
      ..done = 0
      ..total = 0
      ..issue = null;
    _activeTaskId = task.id;
    _emit();
    try {
      final settings = await settingsRepository.load();
      final server = settings.server;
      if (server == null) {
        throw const TranslationFailure(TranslationIssue.rejected);
      }
      final job = await prepare(
        settings,
        task.bookId,
        task.text,
        useGlossary: task.useGlossary,
      );
      _activeJob = job;
      if (_paused) {
        task.status = TranslationTaskStatus.queued;
        return;
      }
      if (task.status == TranslationTaskStatus.cancelled) {
        return;
      }
      final translated = await job.run(
        provider,
        apiKey: _keys[task.id] ?? '',
        onProgress: (done, total) {
          task
            ..done = done
            ..total = total;
          _emit();
        },
      );
      if (task.status == TranslationTaskStatus.cancelled) return;
      await savedRepository.save(
        SavedTranslation(
          bookId: task.bookId,
          chapterIndex: task.chapterIndex,
          title: task.title,
          sourceLang: server.source,
          targetLang: server.target,
          text: translated,
          updatedAtMs: _now().millisecondsSinceEpoch,
        ),
        original: task.text,
      );
      task.status = TranslationTaskStatus.completed;
      if (!_savedBooks.isClosed) _savedBooks.add(task.bookId);
      _keys.remove(task.id);
    } on TranslationFailure catch (error) {
      if (error.issue == TranslationIssue.cancelled && _paused) {
        task.status = TranslationTaskStatus.queued;
      } else if (task.status != TranslationTaskStatus.cancelled) {
        task
          ..status = TranslationTaskStatus.failed
          ..issue = error.issue;
      }
    } on FormatException {
      task
        ..status = TranslationTaskStatus.failed
        ..issue = TranslationIssue.tooLarge;
    } catch (_) {
      if (task.status != TranslationTaskStatus.cancelled) {
        task
          ..status = TranslationTaskStatus.failed
          ..issue = TranslationIssue.unavailable;
      }
    } finally {
      _activeJob = null;
      _activeTaskId = null;
      _emit();
    }
  }

  Future<void> dispose() async {
    _paused = true;
    _activeJob?.cancel();
    _keys.clear();
    await _savedBooks.close();
    await _changes.close();
  }
}
