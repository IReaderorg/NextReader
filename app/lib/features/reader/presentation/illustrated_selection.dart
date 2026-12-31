part of 'source_illustrated_action.dart';

/// Approval belongs to one reader visit, source object and security session.
/// It is never written to preferences, the book or the installed source.
final class IllustratedVisit {
  Object? _owner;
  List<String>? metadata;
  List<String>? images;
  bool? chrome;
  Future<bool>? checkpoint;
  String? _position;
  // Only for chapter changes within this visit. Never transfer approval or
  // a page to another installation, security session or private reader.
  Map<String, IllustratedPosition>? _previewPages;

  void finish(IllustratedProgress progress, {required bool confirm}) {
    final owner = _owner;
    final pending = progress.pending;
    Future<bool> save() async {
      if (pending != null && !await pending) return false;
      if (confirm && owner == _owner) {
        final revision = await progress.confirmPosition();
        if (owner == _owner && revision != null) _position = revision;
      }
      return progress.writable;
    }

    checkpoint = save();
  }

  String? takePosition(SecurityController? security, bool private) {
    final position = _position;
    _position = null;
    if (private || security == null || security.sealed) return null;
    if (_owner case (Source _, Uri _, final gate, final session, false)) {
      if (identical(security, gate) && security.coverSession == session) {
        return position;
      }
    }
    return null;
  }

  void bind(
    Source source,
    Uri book,
    SecurityController? security,
    bool? private,
  ) {
    final owner = (source, book, security, security?.coverSession, private);
    if (_owner == owner) return;
    _owner = owner;
    metadata = null;
    images = null;
    chrome = null;
    checkpoint = null;
    _position = null;
    _previewPages = null;
  }
}

/// The saved reader continues to own its drawer, chapter turns, and title
/// layout. The online child owns only the currently selected chapter.
typedef IllustratedControls = ({
  GlobalKey<ImageChapterViewerState> viewer,
  ImageDisplaySession display,
  ImageBookLayout? layout,
  ValueChanged<ImageBookLayout> choose,
  ValueChanged<ImageBookLayout?>? save,
  bool saved,
  bool saving,
  bool readOnlyProgress,
  bool first,
  bool last,
  Widget drawer,
  ValueChanged<bool> drawerChanged,
  ValueChanged<bool> turn,
});

typedef LinkedIllustratedReader = Widget Function(IllustratedControls controls);

final class _SelectedChapter {
  const _SelectedChapter({
    required this.chapter,
    required this.visit,
    this.link,
    this.chapters,
    this.index = 0,
    this.onSelected,
    this.onDownload,
    this.onText,
  });

  final RemoteChapter chapter;
  final IllustratedVisit visit;
  final IllustratedLink? link;
  final List<RemoteChapter>? chapters;
  final int index;
  final ValueChanged<int>? onSelected;
  final VoidCallback? onDownload;
  final VoidCallback? onText;
}

_IllustratedBook? _chapterOwner(
  SourceRegistry registry,
  Source source,
  RemoteBook book,
  int? bookId,
) {
  final Object provider = registry.repository;
  if (provider is! SelectedIllustratedSource) return null;
  final entry = registry.find(source.id);
  if (entry == null || !entry.enabled || !registry.allows(source.adult)) {
    throw const SourceFailure(SourceIssue.disabled);
  }
  if (!_sameSourceInstall(entry.source, source) ||
      !source.sameOrigin(book.url)) {
    throw const SourceFailure(SourceIssue.changed);
  }
  return _IllustratedBook(
    registry: registry,
    backend: provider,
    source: source,
    book: book,
    index: (
      chapters: const <IllustratedChapter>[],
      origins: List<String>.unmodifiable(
        source.effectiveOrigins.toSet().toList()..sort(),
      ),
      token: null,
    ),
    bookId: bookId,
  );
}

Future<LinkedIllustratedReader?> linkedIllustratedReader({
  required SourceRegistry registry,
  required LinkedLibrary library,
  required ActiveBookLink link,
  required Source source,
  required int bookId,
  required int ordinal,
  required RemoteChapter chapter,
  required IllustratedVisit visit,
  required VoidCallback onText,
  required bool Function() current,
}) async {
  final owner = _chapterOwner(registry, source, link.book, bookId);
  if (owner == null || !current()) return null;
  final mapping = await library.linkedCatalog(
    source.id,
    link.book.url,
    chapterUrl: chapter.url,
  );
  if (!current()) return null;
  if (mapping == null ||
      mapping.book.id != bookId ||
      mapping.revision != link.revision ||
      mapping.ordinal != ordinal ||
      !owner.authorized) {
    throw const SourceFailure(SourceIssue.changed);
  }
  final selected = _SelectedChapter(
    chapter: chapter,
    link: (bookId: bookId, revision: link.revision, ordinal: ordinal),
    visit: visit,
    onText: onText,
  );
  return (IllustratedControls controls) => _IllustratedOnlineReader(
    owner,
    key: ObjectKey(selected),
    selected: selected,
    controls: controls,
  );
}

Widget? previewIllustratedChapter({
  required SourceRegistry registry,
  required Source source,
  required RemoteBook book,
  required List<RemoteChapter> chapters,
  required int index,
  required ValueChanged<int> onSelected,
  required VoidCallback onDownload,
  required VoidCallback onText,
  IllustratedVisit? visit,
}) {
  final _IllustratedBook? owner;
  try {
    if (index < 0 || index >= chapters.length) {
      throw const SourceFailure(SourceIssue.chapterMissing);
    }
    owner = _chapterOwner(registry, source, book, null);
  } on SourceFailure catch (error) {
    // A replacement or revocation can race the transition from Details.
    return Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(leading: const BackButton()),
        body: SafeArea(
          child: EmptyPanel(
            title: context.l10n.imageReaderOnline,
            message: error.issue.label(context.l10n),
          ),
        ),
      ),
    );
  }
  if (owner == null) return null;
  final selected = _SelectedChapter(
    chapter: chapters[index],
    chapters: chapters,
    index: index,
    visit: visit ?? IllustratedVisit(),
    onSelected: onSelected,
    onDownload: onDownload,
    onText: onText,
  );
  return _IllustratedOnlineReader(
    owner,
    key: ObjectKey(selected),
    selected: selected,
  );
}
