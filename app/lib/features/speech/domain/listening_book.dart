import '../../library/domain/library.dart';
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
    this.remember = true,
  }) {
    opened = narration(displayed, 0);
    _active = (
      offset: 0,
      narration: opened,
      translated: translated,
      readingTranslation: translated != null && !showOriginal,
    );
    _plain = showOriginal;
  }

  final Book book;
  final bool remember;
  final int index;
  final List<ChapterInfo> chapters;
  final Chapter original;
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
        : translation ?? translationAt(offset);
    final text = useTranslation ? translated : await prepare(source.text);
    if (text == null || text.trim().isEmpty || text.length > 2000000) {
      throw ArgumentError('Unreadable chapter');
    }
    return (
      offset: offset,
      narration: narration((title: source.title, text: text), offset),
      translated: translated,
      readingTranslation: useTranslation,
    );
  }

  /// Commit only after any active platform session accepted the same content.
  void activate(ListeningEdition next) {
    _active = next;
    _plain = false;
  }

  bool available(int offset) {
    if (isTranslated) return offset == _active.offset;
    if (offset == 0) return true;
    final target = index + offset;
    return target >= 0 &&
        target < chapters.length &&
        chapters[target].available;
  }

  Future<Chapter> raw(int offset) async =>
      offset == 0 ? original : read(index + offset);

  Narration narration(Chapter part, int offset) {
    final ordinal = index + offset;
    final result = Narration.forChapter(
      book,
      ordinal,
      part,
      remember: remember,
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
    final chapter = await raw(offset);
    return narration((
      title: chapter.title,
      text: _plain ? chapter.text : await prepare(chapter.text),
    ), offset);
  }
}

typedef ListeningEdition = ({
  int offset,
  Narration narration,
  String? translated,
  bool readingTranslation,
});
