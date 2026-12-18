part of '../html_catalog.dart';

ChapterSlice _firstChapterPage(Document doc, Source source, Uri book) {
  if (source is ReadWnSource) {
    return (chapters: source.numbered(doc, book), next: null, total: null);
  }
  if (source is FullSource) {
    if (book.hasQuery) {
      throw const SourceFailure('Unexpected book query.');
    }
    if (source.counted) {
      return (
        chapters: const [],
        next: book.replace(query: 'page=1'),
        total: source.pageCount(doc),
      );
    }
    final page = _chapterPage(doc, source.chapters, book, book);
    return (
      chapters: page.chapters,
      next: source.nextPage(doc, book, 1, null),
      total: null,
    );
  }
  final remote = switch (source) {
    PublicSource() => source.chapterArchive(doc),
    MtlSource() => source.chapterList(book),
    FreeWebNovel() => source.pageUrl(book, 1),
    _ => null,
  };
  if (remote != null) return (chapters: const [], next: remote, total: null);
  if (source.toc case final selector?) {
    final url = _href(doc.querySelector(selector), book);
    if (url == null) {
      throw const SourceFailure('Cannot open this table of contents.');
    }
    return (chapters: const [], next: url, total: null);
  }
  if (source is UserSource) return _userDirectory(doc, source, book, book);
  return _chapterPage(doc, source.chapters, book, book);
}

/// Resolve optional archives and forms using the approved transport. Every
/// request owns its progress so concurrent books cannot share cursors.
Future<List<RemoteChapter>> _collectChapters(
  Source source,
  Uri url,
  ChapterSlice initial,
  String? chapterId, {
  required Worker worker,
  required FetchText load,
  required ChapterPost? post,
}) async {
  var selected = initial.chapters;
  if (chapterId != null && source is AllNovelSource) {
    final rawArchive = await load(source.archive(chapterId), source: source);
    final options = await worker(() => source.options(html.parse(rawArchive)));
    if (options.isNotEmpty) selected = options;
  }
  if (chapterId != null && source is PublicSource && post == null) {
    throw const SourceFailure('Cannot request these chapters.');
  }
  if (chapterId != null &&
      post != null &&
      (source is MadaraSource || source is PublicSource)) {
    final attempts = source is MadaraSource && source.hasAlternate
        ? const [false, true]
        : const [false];
    for (final alternate in attempts) {
      final fragment = await post(source, chapterId, alternate: alternate);
      final result = await worker(
        () => _chapterPage(html.parse(fragment), source.chapters, url, url),
      );
      if (result.chapters.isNotEmpty) {
        selected = result.chapters;
        break;
      }
    }
  }
  final chapters = <Uri, RemoteChapter>{
    for (final chapter in selected) chapter.url: chapter,
  };
  final visited = {url};
  var next = initial.next;
  var totalPages = initial.total;
  while (next != null && visited.add(next)) {
    if (visited.length >
        (source is FreeWebNovel ||
                source is ArchiveSource && source.separateDirectory ||
                totalPages != null
            ? 33
            : 32)) {
      throw const SourceFailure('The chapter list exceeds the 32-page limit.');
    }
    final pageUrl = next;
    final htmlPage = await load(pageUrl, source: source);
    final archivePage = visited.length - 1;
    final page = await worker(() {
      if (source is FreeWebNovel) {
        final data = source.pageData(htmlPage);
        final number = int.parse(pageUrl.queryParameters['page']!);
        if (number > data.total ||
            totalPages != null && data.total != totalPages) {
          throw const SourceFailure('The chapter list changed. Try again.');
        }
        final parsed = _chapterPage(
          html.parse(data.html),
          source.chapters,
          source.base,
          url,
        );
        if (parsed.chapters.isEmpty || parsed.chapters.length > 200) {
          throw const SourceFailure('Invalid FreeWebNovel chapter list.');
        }
        return (
          chapters: parsed.chapters,
          next: number < data.total ? source.pageUrl(url, number + 1) : null,
          total: data.total,
        );
      }
      final doc = html.parse(htmlPage);
      if (source is ArchiveSource) {
        return source.following(doc, url, (
          url: pageUrl,
          index: archivePage,
          total: totalPages,
        ));
      }
      if (source is UserSource) {
        return _userDirectory(doc, source, pageUrl, url);
      }
      final parsed = _chapterPage(doc, source.chapters, pageUrl, url);
      if (source is FullSource) {
        final n = int.parse(pageUrl.queryParameters['page']!);
        if (source.counted && parsed.chapters.isEmpty) {
          throw const SourceFailure('An expected chapter page was empty.');
        }
        return (
          chapters: parsed.chapters,
          next: source.nextPage(doc, url, n, totalPages),
          total: totalPages,
        );
      }
      return parsed;
    });
    totalPages = page.total;
    if (archivePage == 1 &&
        source is ArchiveSource &&
        source.replacesInitialLinks(page)) {
      chapters.clear();
    }
    final previous = chapters.length;
    for (final chapter in page.chapters) {
      if (source is FreeWebNovel && chapters.containsKey(chapter.url)) {
        throw const SourceFailure(
          'Repeated chapter in the archive. Try again.',
        );
      }
      chapters.putIfAbsent(chapter.url, () => chapter);
    }
    if (chapters.length > 10000) {
      throw const SourceFailure('The chapter list exceeds 10,000 entries.');
    }
    if (source is ArchiveSource &&
        source.requireNewChapters(page) &&
        previous == chapters.length) {
      throw const SourceFailure('No new entries on the expected chapter page.');
    }
    if (source is FullSource && previous == chapters.length) {
      if (source.counted) {
        throw const SourceFailure('Repeated chapter page.');
      }
      break;
    }
    next = page.next;
  }
  if (source is UserSource && next != null) {
    throw const SourceFailure('The table of contents repeats a page.');
  }
  if (chapters.isEmpty) {
    throw const SourceFailure(
      'No readable chapters found. Check the source rules.',
    );
  }

  final ordered = chapters.values.toList();
  if (source is ArchiveSource) {
    source.sortChapters(ordered);
  }
  return source.chapters.reverse ? ordered.reversed.toList() : ordered;
}

ChapterSlice _chapterPage(
  Document doc,
  ChapterRules rules,
  Uri base,
  Uri book,
) {
  final items = <Uri, RemoteChapter>{};
  final root = book.path.endsWith('/') ? book.path : '${book.path}/';
  for (final item in doc.querySelectorAll(rules.items)) {
    if (rules is MadaraChapters && rules.locked(item)) continue;
    final url = rules is PawLinks
        ? rules.linkFor(item, base)
        : _link(item, rules.link, base);
    if (url == null) continue;
    if ((rules.nextWithinBook != null ||
            rules is MadaraChapters && rules.scoped) &&
        (!url.path.startsWith(root) || url.path == root)) {
      continue;
    }
    final nested = rules is AttributeChapters
        ? _label(item, rules.nestedTitle)
        : '';
    final title = nested.isNotEmpty
        ? nested
        : _label(
            item,
            rules.title,
            rules is AttributeChapters ? 'title' : null,
          );
    if (title.isNotEmpty) {
      if (rules is AttributeChapters &&
          rules.unique &&
          items.containsKey(url)) {
        throw const SourceFailure(
          'Repeated chapter in the archive. Try again.',
        );
      }
      items.putIfAbsent(url, () => (title: title, url: url));
    }
    if (items.length > 10000) {
      throw const SourceFailure('The chapter list exceeds 10,000 entries.');
    }
  }
  final selector = rules.nextWithinBook;
  final next = selector == null
      ? null
      : _href(doc.querySelector(selector), base);
  return (
    chapters: items.values.toList(),
    total: null,
    next: next != null && next.path.startsWith('${root}page/') ? next : null,
  );
}

Future<List<RemoteChapter>> _publicArchive(
  TurkishSource source,
  ArchiveForm first,
  Worker worker,
  ArchivePost? submit,
) async {
  if (submit == null) {
    throw const SourceFailure('Public archive forms are unavailable.');
  }
  final chapters = <Uri, RemoteChapter>{};
  ArchiveForm? next = first;
  int? total;
  while (next != null) {
    final form = next;
    final raw = await submit(source, form);
    final page = await worker(() => source.chaptersPage(raw, form.page));
    if (total != null && total != page.total) {
      throw const SourceFailure('The chapter list changed. Try again.');
    }
    total = page.total;
    final previous = chapters.length;
    for (final chapter in page.entries) {
      chapters.putIfAbsent(chapter.url, () => chapter);
      if (chapters.length > 10000) {
        throw const SourceFailure('The chapter list exceeds 10,000 entries.');
      }
    }
    if (chapters.length == previous) {
      throw const SourceFailure('No new public chapters on the expected page.');
    }
    next = form.after(total);
  }
  return chapters.values.toList().reversed.toList();
}
