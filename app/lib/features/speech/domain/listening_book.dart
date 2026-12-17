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
    required this.translated,
    required this.showOriginal,
    required this.read,
    required this.prepare,
    required this.register,
  }) {
    opened = narration(displayed, 0);
  }

  final Book book;
  final int index;
  final List<ChapterInfo> chapters;
  final Chapter original;
  final String? translated;
  final bool showOriginal;
  final Future<Chapter> Function(int index) read;
  final Future<String> Function(String text) prepare;
  final void Function(Narration, int index) register;
  late final Narration opened;

  bool get isTranslated => translated != null && !showOriginal;
  bool available(int offset) {
    if (offset == 0) return true;
    final target = index + offset;
    return !isTranslated &&
        target >= 0 &&
        target < chapters.length &&
        chapters[target].available;
  }

  Future<Chapter> raw(int offset) async =>
      offset == 0 ? original : read(index + offset);

  Narration narration(Chapter part, int offset) {
    final result = Narration(
      title: '${book.title} · ${part.title}',
      text: part.text,
    );
    register(result, index + offset);
    return result;
  }

  Future<Narration?> load(int offset) async {
    if (!available(offset)) return null;
    if (offset == 0) {
      register(opened, index);
      return opened;
    }
    final chapter = await raw(offset);
    return narration((
      title: chapter.title,
      text: showOriginal ? chapter.text : await prepare(chapter.text),
    ), offset);
  }
}
