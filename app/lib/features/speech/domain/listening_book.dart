import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../translation/domain/saved_translation.dart';
import 'listening_catalog.dart';
import 'speech.dart';

typedef ChapterFetcher = Future<ChapterInfo?> Function(
  int index,
  ChapterInfo expected, {
  required bool Function() active,
  required bool Function() whilePresented,
});

/// The player can move between locally available chapters and, on explicit
/// user selection, fetch an uncached linked chapter into local storage.
/// Opening the player must not fetch data, reapply rules, or request a
/// translation.
final class ListeningBook {
  ListeningBook({
    required this.book,
    required this.index,
    required List<ChapterInfo> chapters,
    ListeningCatalog? catalog,
    required this.original,
    required Chapter displayed,
    required String? translated,
    required this.showOriginal,
    required this.read,
    required this.prepare,
    required this.register,
    this.fetchChapter,
    Chapter? prepared,
    bool? readTranslatedAloud,
    this.saved,
    this.remember = true,
    this.cover,
  }) : catalog = catalog ?? ListeningCatalog.complete(chapters) {
    // The visual chapter can contain two languages. Give the player exactly
    // one edition and reuse the reader's prepared original when available.
    final Chapter spoken;
    final bool readingTranslation;
    if (translated != null &&
        translated.isNotEmpty &&
        (readTranslatedAloud ?? !showOriginal)) {
      spoken = (title: original.title, text: translated);
      readingTranslation = true;
    } else {
      spoken = showOriginal
          ? original
          : prepared ?? (translated == null ? displayed : original);
      readingTranslation = false;
    }
    _prepared = prepared;
    opened = narration(spoken, 0, translated: readingTranslation);
    _active = (
      offset: 0,
      narration: opened,
      translated: translated,
      readingTranslation: readingTranslation,
    );
    _plain = showOriginal;
  }

  final Book book;
  final bool remember;
  final Uint8List? cover;
  final int index;
  final ListeningCatalog catalog;
  List<ChapterInfo> get chapters => catalog.chapters;
  int get chapterCount => catalog.total;
  ChapterInfo? heading(int index) => catalog.heading(index);
  Future<ChapterInfo?> headingAt(
    int index, {
    required bool Function() current,
  }) => catalog.headingAt(index, current: current);
  final Chapter original;
  Chapter? _prepared;
  final SavedTranslationRepository? saved;
  late ListeningEdition _active;
  late bool _plain;
  final bool showOriginal;
  final Future<Chapter> Function(int index) read;
  final Future<String> Function(String text) prepare;
  final void Function(Narration, int index) register;
  final ChapterFetcher? fetchChapter;
  late final Narration opened;

  bool get isTranslated => _active.readingTranslation;
  String? translationAt(int offset) =>
      offset == _active.offset ? _active.translated : null;

  /// Resume only an edition the player was opened for. A previous player
  /// may have moved on while this reader was still showing the first chapter.
  bool follow(Narration current, int offset) {
    if (current.translated != isTranslated) return false;
    if (!isTranslated || current.id == _active.narration.id) return true;
    if (current.bookId != book.id ||
        current.chapterIndex != index + offset ||
        current.remember != remember ||
        !available(offset)) {
      return false;
    }
    _active = (
      offset: offset,
      narration: current,
      translated: current.text,
      readingTranslation: true,
    );
    return true;
  }

  Future<SavedTranslation?> _saved(int offset) async {
    final target = index + offset;
    final entry = await saved?.load(book.id, target, matching: true);
    // Older unbound imports can be displayed explicitly by the reader, but
    // are not evidence that the stored edition matches the chapter now.
    if (entry == null ||
        entry.bookId != book.id ||
        entry.chapterIndex != target ||
        entry.sourceHash.isEmpty ||
        entry.targetLang.trim().isEmpty ||
        entry.text.length > 2000000 ||
        entry.text.trim().isEmpty) {
      return null;
    }
    return entry;
  }

  /// Resolve the language only on an explicit jump. An unsaved translation
  /// remains playable, but cannot select another chapter's language.
  Future<ListeningEdition?> translatedJump(
    int offset, {
    required bool Function() current,
  }) async {
    final before = _active;
    bool active() => current() && before == _active;
    if (!before.readingTranslation || !active()) return null;
    final target = index + offset;
    final row = catalog.window == null
        ? heading(target)
        : await catalog.around(target, current: active);
    if (row == null || !canOpenLoaded(target, row)) return null;
    bool valid() => active() && heading(target) == row;
    final next = await _matchingTranslation(before.narration, offset, valid);
    if (next == null || !valid()) return null;
    final part = (title: row.title, text: next.text);
    return (
      offset: offset,
      narration: narration(part, offset, translated: true),
      translated: next.text,
      readingTranslation: true,
    );
  }

  Future<SavedTranslation?> _matchingTranslation(
    Narration anchor,
    int offset,
    bool Function() current,
  ) async {
    final at = anchor.chapterIndex;
    if (at == null || at < 0 || at >= chapterCount || !current()) return null;
    final from = await _saved(at - index);
    if (!current() || from == null || from.text != anchor.text) return null;
    final next = await _saved(offset);
    if (!current() || next == null || next.targetLang != from.targetLang) {
      return null;
    }
    return next;
  }

  /// One explicit review contains at most five consecutive upcoming chapters.
  /// Indices are local to the book and the end is exclusive.
  ({int start, int end})? cacheRange(Narration anchor, int page) {
    final at = anchor.chapterIndex;
    if (!remember ||
        !anchor.scoped ||
        anchor.bookId != book.id ||
        anchor.translated != isTranslated ||
        at == null ||
        at < 0 ||
        at >= chapterCount - 1 ||
        page < 0) {
      return null;
    }
    const size = 5;
    final remaining = chapterCount - at - 1;
    if (page > (remaining - 1) ~/ size) return null;
    final start = at + 1 + page * size;
    final end = start + size;
    return (start: start, end: end > chapterCount ? chapterCount : end);
  }

  /// Prepare only the requested local edition for an explicit audio review.
  /// Unlike a playback jump this must not register the chapter for listening
  /// history, change the selected text, restore an offset or start a player.
  Future<Narration?> cacheCandidate(
    Narration anchor,
    int target, {
    required bool Function() current,
    int page = 0,
  }) async {
    final range = cacheRange(anchor, page);
    final before = _active;
    bool active() => current() && _active == before;
    if (!active() ||
        range == null ||
        target < range.start ||
        target >= range.end) {
      return null;
    }
    final row = await headingAt(target, current: active);
    if (row == null || !row.available) return null;
    bool valid() => active() && heading(target) == row;
    if (!valid()) return null;
    final offset = target - index;
    final title = row.title;
    final String text;
    if (anchor.translated) {
      final next = await _matchingTranslation(anchor, offset, valid);
      if (next == null || !valid()) return null;
      text = next.text;
    } else {
      // Read again at review and apply time, including on a jump back to
      // the original chapter. A previous player's snapshot can be stale.
      final source = await read(target);
      if (!valid() || source.title != title || source.text.isEmpty) return null;
      text = _plain ? source.text : await prepare(source.text);
    }
    if (!valid() || text.isEmpty || text.length > 262144) return null;
    return Narration.forChapter(
      book,
      target,
      (title: title, text: text),
      remember: true,
      translated: anchor.translated,
    );
  }

  /// Only already translated text or the user's explicit translation job may
  /// enter this session. Loading adjacent chapters cannot contact a service.
  Future<ListeningEdition> edition(
    int offset, {
    required bool useTranslation,
    String? translation,
    bool clearTranslation = false,
  }) async {
    if (!available(offset)) throw StateError('Unavailable chapter');
    final source = await raw(offset);
    final translated = clearTranslation
        ? null
        : translation ??
              translationAt(offset) ??
              (useTranslation ? (await _saved(offset))?.text : null);
    if (useTranslation && translated == null) {
      throw const MissingListeningTranslation();
    }
    final text = useTranslation
        ? translated
        : await _original(source, offset, rulesChanged: clearTranslation);
    if (text == null || text.trim().isEmpty || text.length > 2000000) {
      throw ArgumentError('Unreadable chapter');
    }
    return (
      offset: offset,
      narration: narration(
        (title: source.title, text: text),
        offset,
        translated: useTranslation,
      ),
      translated: translated,
      readingTranslation: useTranslation,
    );
  }

  /// Commit only after any active platform session accepted the same content.
  void activate(ListeningEdition next, {bool rulesChanged = false}) {
    _active = next;
    if (rulesChanged) {
      _plain = false;
      _prepared = null;
    }
  }

  Future<String> _original(
    Chapter chapter,
    int offset, {
    bool rulesChanged = false,
  }) async {
    if (!rulesChanged) {
      if (_plain) return chapter.text;
      if (offset == 0 && _prepared != null) return _prepared!.text;
    }
    return prepare(chapter.text);
  }

  /// A stamped drawer result may be outside the retained playback pages.
  bool canOpenLoaded(int index, ChapterInfo row) =>
      index >= 0 &&
      index < chapterCount &&
      row.available &&
      (!isTranslated || saved != null || index == this.index + _active.offset);

  bool get canFetchRemote =>
      fetchChapter != null && book.sourceId != null && !isTranslated;

  /// Explicit chapter selection can also fetch uncached linked chapters.
  bool canSelectLoaded(int index, ChapterInfo row) =>
      index >= 0 &&
      index < chapterCount &&
      (canOpenLoaded(index, row) || (canFetchRemote && !row.available));

  bool canSelect(int offset) {
    final target = index + offset;
    final row = heading(target);
    return row != null && canSelectLoaded(target, row);
  }

  bool needsFetch(int offset) {
    final target = index + offset;
    final row = heading(target);
    return row != null && !row.available && canFetchRemote;
  }

  /// Fetch an uncached linked chapter on explicit user navigation and update
  /// the shared catalog once it is stored locally.
  Future<bool> ensureAvailable(
    int offset, {
    required bool Function() active,
    required bool Function() whilePresented,
  }) async {
    final target = index + offset;
    if (!active() || target < 0 || target >= chapterCount) return false;
    final row =
        heading(target) ?? await catalog.headingAt(target, current: active);
    if (!active() || row == null) return false;
    if (row.available) return true;
    final fetcher = fetchChapter;
    if (fetcher == null || !canFetchRemote) return false;
    final fresh = await fetcher(
      target,
      row,
      active: active,
      whilePresented: whilePresented,
    );
    if (!active() ||
        fresh == null ||
        !fresh.available ||
        fresh.title != row.title) {
      return false;
    }
    catalog.markAvailable(target, fresh);
    return true;
  }

  bool available(int offset) {
    final target = index + offset;
    final row = heading(target);
    return row != null && canOpenLoaded(target, row);
  }

  Future<Chapter> raw(int offset) async =>
      offset == 0 ? original : read(index + offset);

  Narration narration(Chapter part, int offset, {bool translated = false}) {
    final ordinal = index + offset;
    final result = Narration.forChapter(
      book,
      ordinal,
      part,
      remember: remember,
      translated: translated,
      cover: remember ? cover : null,
    );
    // A private queue can outlive the reader that started it.
    if (remember) register(result, ordinal);
    return result;
  }

  Future<Narration?> load(int offset) async {
    final before = _active;
    final target = index + offset;
    bool current() => _active == before;
    final row = catalog.window == null
        ? heading(target)
        : await catalog.around(target, current: current);
    if (row == null || !canOpenLoaded(target, row)) return null;
    bool valid() => current() && heading(target) == row;
    if (!valid()) return null;
    if (offset == before.offset) {
      if (remember) register(before.narration, target);
      return before.narration;
    }
    // Automatic queue preparation must never fall back to another language.
    if (isTranslated) return null;
    final chapter = await raw(offset);
    if (!valid() || chapter.title != row.title) return null;
    final text = await _original(chapter, offset);
    if (!valid()) return null;
    return narration((title: chapter.title, text: text), offset);
  }
}

final class MissingListeningTranslation implements Exception {
  const MissingListeningTranslation();
}

typedef ListeningEdition = ({
  int offset,
  Narration narration,
  String? translated,
  bool readingTranslation,
});
