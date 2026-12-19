import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/design/chapter_body.dart';

import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart';
import '../../library/presentation/book_header.dart';
import '../domain/source.dart';
import '../domain/use_cases.dart';
import 'browse_page.dart';
import 'catalog_cover.dart';
import 'shared.dart';
import 'source_comparison_page.dart';
import 'source_report_sheet.dart';

class DetailsPage extends StatefulWidget {
  const DetailsPage({super.key, required this.match, required this.onSave});
  final BookMatch match;
  final SaveSelection onSave;
  @override
  State<DetailsPage> createState() => _DetailsPageState();
}

class _DetailsPageState extends State<DetailsPage> {
  late Future<BookDetails> _detail = _fetch();
  final _selected = <Uri>{};
  bool _selecting = false;
  bool _busy = false;
  bool _saved = false;
  Future<BookDetails> _fetch() =>
      DownloadScope.of(context).catalog
          .details(widget.match.source, widget.match.book);

  void _toggle(Uri uri) => setState(() {
    if (!_selected.remove(uri)) _selected.add(uri);
  });

  Future<void> _save(BookDetails details, List<RemoteChapter> chapters) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onSave(widget.match.source, details, chapters);
      if (!mounted) return;
      _selected.clear();
      _selecting = false;
      _saved = true;
      notify(
        context,
        chapters.isEmpty
            ? context.l10n.addedToLibrary
            : context.l10n.catalogSaved,
      );
    } catch (error) {
      if (mounted) notify(context, sourceMessage(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => sourceAccess(
    DownloadScope.of(context).registry,
    widget.match.source.adult,
    _content,
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.match.source.name)),
    body: SourceBody(
      child: FutureBuilder<BookDetails>(
        future: _detail,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return ListView(
              children: [
                SourceMessage(
                  sourceMessage(context.l10n, snapshot.error),
                  retry: () => setState(() {
                    _detail = _fetch();
                  }),
                ),
              ],
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return _body(snapshot.requireData);
        },
      ),
    ),
  );

  Widget _body(BookDetails detail) {
    final s = context.l10n;
    final book = detail.book;
    final theme = Theme.of(context);
    final chapters = detail.chapters;
    final batch = _selecting
        ? chapters.where((c) => _selected.contains(c.url)).toList()
        : chapters;
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: Space.sheet,
            itemCount: chapters.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    BookHeader(
                      title: book.title,
                      author: book.author,
                      source: widget.match.source.name,
                      chapters: chapters.length,
                      read: 0,
                      cover: (width) => SizedBox(
                        width: width,
                        height: width * 1.5,
                        child: CatalogCover(
                          source: widget.match.source,
                          book: book.url,
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            icon: Icon(
                              _saved
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                            ),
                            label: Text(_saved ? s.inLibrary : s.addToLibrary),
                            onPressed: _busy || chapters.isEmpty || _saved
                                ? null
                                : () => _save(detail, const []),
                          ),
                        ),
                        const SizedBox(width: Space.sm),
                        IconButton.filledTonal(
                          tooltip: context.l10n.comparisonTitle,
                          icon: const Icon(Icons.compare_arrows_rounded),
                          onPressed: () {
                            Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => SourceComparisonPage(
                                  bookTitle: book.title,
                                  currentChapters: chapters.length,
                                  adult: widget.match.source.adult,
                                  currentSourceId: widget.match.source.id,
                                  onSave: widget.onSave,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: Space.xs),
                        IconButton.filledTonal(
                          tooltip: context.l10n.sourceReportTitle,
                          icon: const Icon(Icons.public_rounded),
                          onPressed: () {
                            final registry = DownloadScope.of(context).registry;
                            final installed = registry.find(
                              widget.match.source.id,
                            );
                            if (installed != null) {
                              showSourceReportSheet(
                                context,
                                installed,
                                registry: registry,
                              );
                            } else {
                              notify(context, context.l10n.sourceReportFailed);
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.sm),
                    BookSynopsis(text: detail.summary),
                    if (widget.match.source.canSearch)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => BrowsePage(
                                sources: [widget.match.source],
                                onSave: widget.onSave,
                              ),
                            ),
                          ),
                          icon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 18,
                          ),
                          label: Text(s.catalogRelated),
                        ),
                      ),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          s.bookCount(chapters.length),
                          style: theme.textTheme.titleMedium,
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _selecting = !_selecting;
                                  _selected.clear();
                                }),
                          child: Text(
                            _selecting
                                ? s.catalogCancelSelection
                                : s.selectChapters,
                          ),
                        ),
                      ],
                    ),
                    const Divider(),
                  ],
                );
              }
              final chapter = chapters[index - 1];
              if (_selecting) {
                return CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(chapter.title),
                  value: _selected.contains(chapter.url),
                  onChanged: _busy ? null : (_) => _toggle(chapter.url),
                );
              }
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(chapter.title),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _busy
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => _LiveChapter(
                            source: widget.match.source,
                            chapters: chapters,
                            start: index - 1,
                          ),
                        ),
                      ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.page,
            Space.xs,
            Space.page,
            Space.md,
          ),
          child: _busy
              ? const LinearProgressIndicator()
              : SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.download_outlined),
                    onPressed: batch.isEmpty
                        ? null
                        : () => _save(detail, batch),
                    label: Text(
                      _selecting
                          ? s.catalogDownload(batch.length)
                          : s.downloadAll,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _LiveChapter extends StatefulWidget {
  const _LiveChapter({
    required this.source,
    required this.chapters,
    required this.start,
  });
  final Source source;
  final List<RemoteChapter> chapters;
  final int start;
  @override
  State<_LiveChapter> createState() => _LiveChapterState();
}

class _LiveChapterState extends State<_LiveChapter> {
  late int _index = widget.start;
  late Future<String> _text = _read();
  Future<String> _read() =>
      DownloadScope.of(context).catalog
          .read(widget.source, widget.chapters[_index]);
  void _jump(int index) => setState(() {
    _index = index;
    _text = _read();
  });

  @override
  Widget build(BuildContext context) => sourceAccess(
    DownloadScope.of(context).registry,
    widget.source.adult,
    _content,
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.chapters[_index].title)),
    body: SafeArea(
      child: FutureBuilder<String>(
        future: _text,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return ListView(
            key: ValueKey(_index),
            padding: const EdgeInsets.fromLTRB(
              Space.page,
              Space.md,
              Space.page,
              Space.target,
            ),
            children: [
              if (snapshot.hasError)
                SourceMessage(
                  sourceMessage(context.l10n, snapshot.error),
                  retry: () => _jump(_index),
                )
              else
                ChapterBody(text: snapshot.requireData),
              const SizedBox(height: Space.xl),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    onPressed: _index == 0 ? null : () => _jump(_index - 1),
                    tooltip: context.l10n.previousChapter,
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Text(
                    context.l10n.chapterRatio(
                      _index + 1,
                      widget.chapters.length,
                    ),
                    semanticsLabel: context.l10n.chapterPosition(
                      _index + 1,
                      widget.chapters.length,
                    ),
                  ),
                  IconButton(
                    onPressed: _index == widget.chapters.length - 1
                        ? null
                        : () => _jump(_index + 1),
                    tooltip: context.l10n.nextChapter,
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    ),
  );
}
