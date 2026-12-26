part of 'speech_sheet.dart';

/// Owned by one foreground narration. Keep only the last successful page,
/// plus a short trail of offsets for explicit Back requests.
class _SpokenFindMemory {
  final pages = <({int from, int base})>[];
  String query = '';
  TextResults? page;
  int? selected;
  double scroll = 0;

  void clear() {
    pages.clear();
    query = '';
    page = null;
    selected = null;
    scroll = 0;
  }
}

class _SpokenFind extends StatefulWidget {
  const _SpokenFind(this.text, this.current, this.memory);
  final String text;
  final bool Function() current;
  final _SpokenFindMemory memory;

  @override
  State<_SpokenFind> createState() => _SpokenFindState();
}

class _SpokenFindState extends State<_SpokenFind> {
  late final _query = TextEditingController(text: widget.memory.query);
  late final _scroll = ScrollController(
    keepScrollOffset: false,
    initialScrollOffset: widget.memory.scroll,
  )..addListener(_rememberScroll);
  bool _editing = false;
  late bool _hasQuery = widget.memory.query.isNotEmpty;
  TextResults? get _page => _editing ? null : widget.memory.page;
  List<({int from, int base})> get _pages => widget.memory.pages;
  String Function(AppStrings)? _error;
  bool _loading = false;
  bool _picked = false;
  int _revision = 0;

  bool get _current =>
      mounted &&
      !_picked &&
      widget.current() &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _rememberScroll() {
    if (!_picked && !_loading && _page != null && _scroll.hasClients) {
      widget.memory.scroll = _scroll.offset
          .clamp(0.0, _scroll.position.maxScrollExtent)
          .toDouble();
    }
  }

  void _edit(String text) {
    _revision++;
    if (_editing && _error == null && _hasQuery == text.isNotEmpty) return;
    setState(() {
      _editing = true;
      _hasQuery = text.isNotEmpty;
      if (text.isEmpty) widget.memory.clear();
      _error = null;
    });
  }

  Future<void> _search([int direction = 0]) async {
    if (!_current || _loading) return;
    final revision = _revision;
    final query = _query.text.trim();
    if (query.isEmpty || query.length > 256) {
      setState(() => _error = (s) => s.noteQueryLength);
      return;
    }
    final next = _page?.next;
    if (direction > 0 && next == null ||
        direction < 0 && (_page == null || _pages.length < 2)) {
      return;
    }
    final target = direction < 0
        ? _pages[_pages.length - 2]
        : direction > 0
        ? (from: next!.offset, base: _pages.last.base + _page!.hits.length)
        : (from: 0, base: 0);
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      const limit = 50;
      final result = await findSpokenText(
        widget.text,
        query,
        from: target.from,
        limit: limit,
      );
      if (!_current || revision != _revision) return;
      final cursor = result.next;
      if (result.hits.length > limit ||
          cursor != null &&
              (cursor.chapter != 0 ||
                  cursor.offset <= target.from ||
                  cursor.offset > widget.text.length)) {
        throw const FormatException();
      }
      var previous = target.from - 1;
      for (final hit in result.hits) {
        if (hit.index != 0 ||
            hit.start <= previous ||
            hit.end <= hit.start ||
            hit.end > widget.text.length) {
          throw const FormatException();
        }
        previous = hit.start;
      }
      if (direction == 0) _pages.clear();
      if (direction < 0) {
        _pages.removeLast();
      } else {
        _pages.add(target);
        if (_pages.length > 32) _pages.removeAt(0);
      }
      widget.memory
        ..query = query
        ..page = result
        ..selected = null
        ..scroll = 0;
      _editing = false;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (error) {
      if (!_current || revision != _revision) return;
      _error = switch (error) {
        UnsupportedError() ||
        UnimplementedError() ||
        MissingPluginException() => (s) => s.listeningFindUnavailable,
        ArgumentError() => (s) => s.noteQueryLength,
        _ => (s) => s.listeningFindFailed,
      };
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final page = _page;
    final hits = page?.hits ?? const <TextHit>[];
    final base = _pages.isEmpty ? 0 : _pages.last.base;
    final status =
        _error?.call(s) ??
        (page == null
            ? s.listeningFindHint
            : hits.isNotEmpty
            ? s.readingFlowResultRange(base + 1, base + hits.length)
            : page.next == null
            ? s.noResultsFound
            : s.readingFlowContinueFind);
    return ListView.builder(
      controller: _scroll,
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: hits.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _query,
                      autofocus: page == null && !_loading && _error == null,
                      enableIMEPersonalizedLearning: false,
                      enableSuggestions: false,
                      autocorrect: false,
                      textInputAction: TextInputAction.search,
                      onChanged: _edit,
                      onSubmitted: (_) => _search(),
                      decoration: InputDecoration(
                        labelText: s.listeningFindSpoken,
                        prefixIcon: !_hasQuery
                            ? null
                            : IconButton(
                                tooltip: s.clearSearch,
                                icon: const Icon(Icons.clear_rounded),
                                onPressed: () {
                                  _query.clear();
                                  _edit('');
                                },
                              ),
                        suffixIcon: IconButton(
                          tooltip: s.search,
                          icon: const Icon(Icons.search_rounded),
                          onPressed: _loading ? null : () => _search(),
                        ),
                      ),
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
              const SizedBox(height: Space.sm),
              if (_loading)
                const LoadingBar()
              else
                Semantics(liveRegion: true, child: Text(status)),
            ],
          );
        }
        if (index > hits.length) {
          return Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              if (page != null && _pages.length > 1)
                TextButton(
                  onPressed: _loading ? null : () => _search(-1),
                  child: Text(s.back),
                ),
              if (page?.next != null)
                TextButton(
                  onPressed: _loading ? null : () => _search(1),
                  child: Text(hits.isEmpty ? s.next : s.nextPage),
                ),
            ],
          );
        }
        final hit = hits[index - 1];
        return ListTile(
          selected: widget.memory.selected == hit.start,
          leading: Text(s.formatNumber(base + index)),
          title: Text(
            hit.excerpt,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _loading
              ? null
              : () {
                  if (!_current || _loading || _page != page) return;
                  _rememberScroll();
                  widget.memory.selected = hit.start;
                  _picked = true;
                  Navigator.pop(context, hit);
                },
        );
      },
    );
  }
}
