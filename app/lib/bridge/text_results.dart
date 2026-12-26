import '../features/library/domain/notebook.dart' show TextResults;
import 'wire.dart' as wire;

TextResults textResults(wire.SearchPage page) => (
  hits: [
    for (final hit in page.hits)
      (
        index: hit.index,
        title: hit.title,
        start: hit.startUtf16,
        end: hit.endUtf16,
        excerpt: hit.excerpt,
      ),
  ],
  next: page.nextIndex == null
      ? null
      : (chapter: page.nextIndex!, offset: page.nextUtf16),
);
