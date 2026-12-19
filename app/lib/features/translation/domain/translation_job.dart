import 'dart:math';

import 'reading_rules.dart';
import 'translation_settings.dart';

enum TranslationIssue {
  cancelled,
  timeout,
  rejected,
  credentials,
  busy,
  unavailable,
  tooLarge,
  badResponse,
  empty,
}

final class TranslationFailure implements Exception {
  const TranslationFailure(this.issue);
  final TranslationIssue issue;
}

final class Cancellation {
  bool _cancelled = false;
  final _callbacks = <void Function()>{};

  void check() {
    if (_cancelled) throw const TranslationFailure(TranslationIssue.cancelled);
  }

  void Function() onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
    return () => _callbacks.remove(callback);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final callback in _callbacks.toList()) {
      callback();
    }
    _callbacks.clear();
  }
}

abstract interface class TranslationProvider {
  Future<List<String>> translate({
    required TranslationServer server,
    required List<String> texts,
    required String apiKey,
    required Cancellation cancellation,
  });
}

/// Run the approved text through the engine before dividing it into
/// provider-sized batches. The processor never receives credentials.
final class PrepareTranslation {
  const PrepareTranslation(this.worker, {required this.prepareText});
  final Future<TranslationJob> Function(TranslationJob Function()) worker;
  final PrepareText prepareText;

  Future<TranslationJob> call(
    TranslationSettings settings,
    int bookId,
    String text, {
    required bool useGlossary,
  }) async {
    if (text.length > TranslationJob.maxInput) {
      throw const TranslationFailure(TranslationIssue.tooLarge);
    }
    final String prepared;
    try {
      prepared = await prepareText(bookId, text, glossary: useGlossary);
    } on RuleFailure catch (e) {
      final issue = switch (e.issue) {
        RuleIssue.tooLong ||
        RuleIssue.expansion ||
        RuleIssue.complexity => TranslationIssue.tooLarge,
        _ => TranslationIssue.unavailable,
      };
      throw TranslationFailure(issue);
    }
    final server = settings.server!;
    return worker(() => TranslationJob(prepared, server));
  }
}

typedef _Span = ({int start, int end});

/// A single approved request. Completed batches exist only in this job so
/// retry never sends the successful portion of the chapter a second time.
final class TranslationJob {
  TranslationJob(
    this._text,
    this.server, {
    int maxChars = 2000,
    int maxItems = 32,
  }) {
    if (_text.length > maxInput ||
        maxChars < 2 ||
        maxChars > 2000 ||
        maxItems < 1 ||
        maxItems > 32) {
      throw const TranslationFailure(TranslationIssue.tooLarge);
    }
    var count = 0;
    for (final span in _spans(_text, maxChars)) {
      final size = span.end - span.start;
      if (_batches.isEmpty ||
          count + size > maxChars ||
          _batches.last.length >= maxItems) {
        if (_batches.length >= 256) {
          throw const TranslationFailure(TranslationIssue.tooLarge);
        }
        _batches.add([]);
        count = 0;
      }
      count += size;
      _batches.last.add(span);
    }
    if (_batches.isEmpty) {
      throw const TranslationFailure(TranslationIssue.empty);
    }
  }

  static const maxInput = 500000;
  static const maxOutput = 2000000;
  final TranslationServer server;
  final String _text;
  final _batches = <List<_Span>>[];
  final _cancel = Cancellation();
  final _result = StringBuffer();
  bool _running = false;
  int _offset = 0;
  int _done = 0;

  void cancel() => _cancel.cancel();

  Future<String> run(
    TranslationProvider provider, {
    String apiKey = '',
    void Function(int done, int total)? onProgress,
  }) async {
    _cancel.check();
    if (_running) throw const TranslationFailure(TranslationIssue.busy);
    _running = true;
    try {
      onProgress?.call(_done, _batches.length);
      while (_done < _batches.length) {
        _cancel.check();
        final batch = _batches[_done];
        final translated = await provider.translate(
          server: server,
          apiKey: apiKey,
          cancellation: _cancel,
          texts: [for (final s in batch) _text.substring(s.start, s.end)],
        );
        _cancel.check();
        if (translated.length != batch.length ||
            translated.any((v) => v.trim().isEmpty)) {
          throw const TranslationFailure(TranslationIssue.badResponse);
        }
        // Validate a complete batch before advancing the retry cursor.
        var size = _result.length;
        var position = _offset;
        for (final (i, span) in batch.indexed) {
          size += span.start - position + translated[i].length;
          position = span.end;
        }
        if (size + _text.length - position > maxOutput) {
          throw const TranslationFailure(TranslationIssue.tooLarge);
        }
        for (final (i, span) in batch.indexed) {
          _result
            ..write(_text.substring(_offset, span.start))
            ..write(translated[i]);
          _offset = span.end;
        }
        _done++;
        onProgress?.call(_done, _batches.length);
      }
      _cancel.check();
      return _result.toString() + _text.substring(_offset);
    } finally {
      _running = false;
    }
  }

  static Iterable<_Span> _spans(String text, int limit) sync* {
    final separator = RegExp(r'[\s.!?。！？]');
    for (final line in RegExp(r'[^\r\n]+').allMatches(text)) {
      var cursor = line.start;
      while (cursor < line.end) {
        var end = min(cursor + limit, line.end);
        if (end < line.end) {
          final previous = text.codeUnitAt(end - 1);
          if (previous >= 0xd800 && previous <= 0xdbff) end--;
          for (int i = end; i > cursor + limit ~/ 2; i--) {
            if (separator.hasMatch(text[i - 1])) {
              end = i;
              break;
            }
          }
        }
        final part = text.substring(cursor, end);
        final value = part.trim();
        if (value.isNotEmpty) {
          final start = cursor + part.indexOf(value);
          yield (start: start, end: start + value.length);
        }
        cursor = end;
      }
    }
  }
}
