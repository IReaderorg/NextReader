import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../domain/source.dart';
import '../domain/use_cases.dart';
import '../source_services.dart';
import 'details_page.dart';
import 'shared.dart';

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.sources, required this.onSave});
  final List<Source> sources;
  final SaveSelection onSave;
  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  final _input = TextEditingController();
  bool get _multi => widget.sources.length > 1;
  bool get _search => _multi || widget.sources.first.search != null;
  bool get _browse => !_multi && widget.sources.first.browse != null;

  Future<Results>? _results;
  String _query = '';
  int _page = 1;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    if (_browse) _request(1);
  }

  void _request(int page) {
    _page = page;
    final generation = ++_generation;
    if (_query.isEmpty && !_browse) {
      _results = null;
      return;
    }
    _results = FindBooks(catalog)(
      widget.sources,
      _query,
      page,
      cancelled: () => !mounted || generation != _generation,
    );
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    setState(() {
      _query = _input.text.trim();
      _request(1);
    });
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _multi ? 'Search all sources' : widget.sources.single.name;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SourceBody(
        child: Column(
          children: [
            if (_search)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.page,
                  Space.xs,
                  Space.page,
                  Space.md,
                ),
                child: TextField(
                  controller: _input,
                  autofocus: !_browse,
                  maxLength: 200,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: 'Search books',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: 'Search',
                      icon: const Icon(Icons.search),
                      onPressed: _submit,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _results == null
                  ? const SourceMessage(
                      'Enter a book title to search.',
                      icon: Icons.search,
                    )
                  : FutureBuilder<Results>(
                      future: _results,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        if (snapshot.hasError) {
                          return SourceMessage(
                            message(snapshot.error),
                            retry: () => setState(() => _request(_page)),
                          );
                        }
                        return _list(snapshot.requireData);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(Results result) {
    return ListView.builder(
      key: ValueKey((_query, _page)),
      padding: const EdgeInsets.fromLTRB(
        Space.page,
        0,
        Space.page,
        Space.section,
      ),
      itemCount: result.matches.length + 1,
      itemBuilder: (context, index) {
        if (index == result.matches.length) {
          return Column(
            children: [
              if (result.matches.isEmpty && result.errors.isEmpty)
                const SourceMessage(
                  'No books found.',
                  icon: Icons.search_off_rounded,
                ),
              if (result.errors.isNotEmpty)
                SourceMessage(
                  result.errors.take(3).join('\n'),
                  retry: () => setState(() => _request(_page)),
                ),
              if (_page > 1 || result.hasNext)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Previous page',
                      onPressed: _page > 1
                          ? () => setState(() => _request(_page - 1))
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded),
                    ),
                    Text('Page $_page'),
                    IconButton(
                      tooltip: 'Next page',
                      onPressed: result.hasNext
                          ? () => setState(() => _request(_page + 1))
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded),
                    ),
                  ],
                ),
            ],
          );
        }
        final match = result.matches[index];
        final author = [
          if (match.book.author.isNotEmpty) match.book.author,
          if (_multi) match.source.name,
        ].join(' · ');
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.menu_book_rounded),
          title: Text(match.book.title),
          subtitle: author.isEmpty ? null : Text(author),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => DetailsPage(match: match, onSave: widget.onSave),
            ),
          ),
        );
      },
    );
  }
}
