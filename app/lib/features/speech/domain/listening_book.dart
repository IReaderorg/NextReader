import '../../library/domain/library.dart';
import '../../translation/domain/saved_translation.dart';
import 'speech.dart';

/// The player can move only between locally available chapters. Opening the
/// player must not fetch data, reapply rules, or request a translation.
final class ListeningBook {
  ListeningBook({
    required this.book,
    required this.index,
    required this.chapters,
    required this.original,
    required Chapter displayed,
    required String? translated,
    required this.showOriginal,
    required this.read,
    required this.prepare,
    required this.register,
    Chapter? prepared,
    bool? readTranslatedAloud,
    this.saved,
    this.remember = true,
  }) {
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
  final int index;
  final List<ChapterInfo> chapters;
  final Chapter original;
  Chapter? _prepared;
  final SavedTranslationRepository? saved;
  late ListeningEdition _active;
  late bool _plain;
  final bool showOriginal;
  final Future<Chapter> Function(int index) read;
  final Future<String> Function(String text) prepare;
  final void Function(Narration, int index) register;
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
    if (!before.readingTranslation || !available(offset) || !current()) {
      return null;
    }
    final from = await _saved(before.offset);
    if (!current() ||
        before != _active ||
        from == null ||
        from.text != before.narration.text) {
      return null;
    }
    final next = await _saved(offset);
    if (!current() ||
        before != _active ||
        next == null ||
        next.targetLang != from.targetLang) {
      return null;
    }
    final part = (title: chapters[index + offset].title, text: next.text);
    return (
      offset: offset,
      narration: narration(part, offset, translated: true),
      translated: next.text,
      readingTranslation: true,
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

  bool available(int offset) {
    if (isTranslated && saved == null) return offset == _active.offset;
    if (offset == 0) return true;
    final target = index + offset;
    return target >= 0 &&
        target < chapters.length &&
        chapters[target].available;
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
    );
    // A private queue can outlive the reader that started it.
    if (remember) register(result, ordinal);
    return result;
  }

  Future<Narration?> load(int offset) async {
    if (!available(offset)) return null;
    if (offset == _active.offset) {
      if (remember) register(_active.narration, index + offset);
      return _active.narration;
    }
    // Automatic queue preparation must never fall back to another language.
    if (isTranslated) return null;
    final chapter = await raw(offset);
    return narration((
      title: chapter.title,
      text: await _original(chapter, offset),
    ), offset);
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
