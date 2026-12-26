part of 'speech_sheet.dart';

/// Keep only the visible page of excerpts. Each request is an explicit
/// search or page action, including scans that return an empty page.
class _SpokenFind extends StatefulWidget {
  const _SpokenFind(this.text, this.current);
  final String text;
  final bool Function() current;

  @override
  State<_SpokenFind> createState() => _SpokenFindState();
}

class _SpokenFindState extends State<_SpokenFind> {
  final _query = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _pages = <({int from, int base})>[];
  TextResults? _page;
  String Function(AppStrings)? _error;
  bool _loading = false;
  bool _picked = false;
  int _revision = 0;

  bool get _current => mounted && !_picked && widget.current() &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _edit(String _) {
    _revision++;
    if (_page == null && _error == null) return;
    setState(() {
      _pages.clear();
      _page = null;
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
    if (direction > 0 && next == null || direction < 0 && _pages.length < 2) return;
    final target = direction < 0
        ? _pages[_pages.length - 2]
        : direction > 0
        ? (from: next!.offset, base: _pages.last.base + _page!.hits.length)
        : (from: 0, base: 0);
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      const limit = 50;
      final result = await findSpokenText(
        widget.text, query, from: target.from, limit: limit,
      );
      if (!_current || revision != _revision) return;
      final cursor = result.next;
      if (result.hits.length > limit || cursor != null &&
          (cursor.chapter != 0 || cursor.offset <= target.from ||
              cursor.offset > widget.text.length)) throw const FormatException();
      var previous = target.from - 1;
      for (final hit in result.hits) {
        if (hit.index != 0 || hit.start <= previous || hit.end <= hit.start ||
            hit.end > widget.text.length) throw const FormatException();
        previous = hit.start;
      }
      if (direction == 0) _pages.clear();
      if (direction < 0) {
        _pages.removeLast();
      } else {
        _pages.add(target);
      }
      _page = result;
    } catch (error) {
      if (!_current || revision != _revision) return;
      _error = switch (error) {
        UnsupportedError() || UnimplementedError() || MissingPluginException() =>
          (s) => s.listeningFindUnavailable,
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
    final status = _error?.call(s) ?? (page == null
        ? s.listeningFindHint
        : hits.isNotEmpty
        ? s.readingFlowResultRange(base + 1, base + hits.length)
        : page.next == null ? s.noResultsFound : s.readingFlowContinueFind);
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
              if (_pages.length > 1)
                TextButton(onPressed: _loading ? null : () => _search(-1), child: Text(s.back)),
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
          leading: Text(s.formatNumber(base + index)),
          title: Text(hit.excerpt, maxLines: 4, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _loading ? null : () {
            if (!_current || _loading || _page != page) return;
            _picked = true;
            Navigator.pop(context, hit);
          },
        );
      },
    );
  }
}
