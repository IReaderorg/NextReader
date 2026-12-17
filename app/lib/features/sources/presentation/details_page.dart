import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/design/chapter_body.dart';

import '../domain/source.dart';
import '../domain/use_cases.dart';
import '../source_services.dart';
import 'shared.dart';

class DetailsPage extends StatefulWidget {
  const DetailsPage({super.key, required this.match, required this.onSave});
  final BookMatch match;
  final SaveBook onSave;
  @override
  State<DetailsPage> createState() => _DetailsPageState();
}

class _DetailsPageState extends State<DetailsPage> {
  late Future<BookDetails> _detail = _fetch();
  final _selected = <Uri>{};
  bool _selecting = false;
  bool _cancelled = false;
  int? _completed;
  bool get _busy => _completed != null;
  Future<BookDetails> _fetch() =>
      catalog.details(widget.match.source, widget.match.book);

  void _toggle(Uri uri) => setState(() {
    if (!_selected.remove(uri)) _selected.add(uri);
  });

  Future<void> _save(RemoteBook book, List<RemoteChapter> chapters) async {
    _cancelled = false;
    setState(() => _completed = 0);
    try {
      await SaveOffline(catalog, widget.onSave)(
        (source: widget.match.source, book: book),
        chapters,
        progress: (value) => setState(() => _completed = value),
        cancelled: () => !mounted || _cancelled,
      );
      if (!mounted || _cancelled) return;
      _selected.clear();
      _selecting = false;
      notify(context, 'Saved to your library');
    } catch (error) {
      if (mounted && !_cancelled) notify(context, message(error));
    } finally {
      if (mounted) setState(() => _completed = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.match.source.name)),
    body: SourceBody(
      child: FutureBuilder<BookDetails>(
        future: _detail,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return ListView(
              children: [
                SourceMessage(
                  message(snapshot.error),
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
                    Text(book.title, style: theme.textTheme.headlineMedium),
                    if (book.author.isNotEmpty)
                      Text(
                        book.author,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    if (detail.summary.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Text(
                          detail.summary,
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                    const SizedBox(height: Space.page),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${chapters.length} chapters',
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
                            _selecting ? 'Cancel selection' : 'Select chapters',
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
              ? Column(
                  children: [
                    LinearProgressIndicator(value: _completed! / batch.length),
                    TextButton(
                      onPressed: _cancelled || _completed == batch.length
                          ? null
                          : () => setState(() => _cancelled = true),
                      child: Text(
                        _cancelled
                            ? 'Cancelling…'
                            : _completed == batch.length
                            ? 'Saving…'
                            : 'Cancel · $_completed of ${batch.length}',
                      ),
                    ),
                  ],
                )
              : SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.download_outlined),
                    onPressed: batch.isEmpty ? null : () => _save(book, batch),
                    label: Text(
                      _selecting
                          ? 'Save ${batch.length} offline'
                          : 'Save book offline',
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
      catalog.read(widget.source, widget.chapters[_index]);
  void _jump(int index) => setState(() {
    _index = index;
    _text = _read();
  });

  @override
  Widget build(BuildContext context) => Scaffold(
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
                  message(snapshot.error),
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
                    tooltip: 'Previous chapter',
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Text('${_index + 1} / ${widget.chapters.length}'),
                  IconButton(
                    onPressed: _index == widget.chapters.length - 1
                        ? null
                        : () => _jump(_index + 1),
                    tooltip: 'Next chapter',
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
