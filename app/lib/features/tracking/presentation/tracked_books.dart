part of 'tracking_page.dart';

class _TrackedBooksPage extends StatefulWidget {
  const _TrackedBooksPage({
    required this.account,
    required this.service,
    required this.sync,
  });

  final TrackerInfo account;
  final TrackingService service;
  final TrackerSync sync;

  @override
  State<_TrackedBooksPage> createState() => _TrackedBooksPageState();
}

class _TrackedBooksPageState extends State<_TrackedBooksPage> {
  final _editor = GlobalKey<_EditTrackingState>();
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  late TrackerInfo _account;
  List<TrackedBook> _books = const [];
  List<TrackedBook> _visible = const [];
  TrackIssue? _issue;
  bool _busy = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _account = widget.account;
    _load(initial: true);
  }

  bool _sameAccount(TrackerInfo a, TrackerInfo b) =>
      a.tracker == b.tracker && a.name == b.name && a.host == b.host;

  @override
  void didUpdateWidget(_TrackedBooksPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.account;
    final next = widget.account;
    final changed = !identical(oldWidget.service, widget.service) ||
        !identical(oldWidget.sync, widget.sync) ||
        !_sameAccount(old, next);
    if (!changed && old.revision == next.revision &&
        old.connected == next.connected && old.unreadable == next.unreadable) {
      return;
    }
    if (changed || !next.connected || next.unreadable) {
      _editor.currentState?._expire();
      _search.clear();
      _books = _visible = const [];
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } else if (old.revision != next.revision) {
      _editor.currentState?._accountChanged(next);
    }
    _account = next;
    _busy = false;
    _load(initial: true);
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    _visible = query.isEmpty
        ? _books
        : _books.where((book) => book.title.toLowerCase().contains(query))
            .toList(growable: false);
  }

  void _searchChanged() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(_filter);
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<TrackerInfo> _readAccount({int? bookId}) async {
    final expected = _account;
    final rows = await widget.service.accounts(bookId: bookId);
    final fresh = rows.where((row) => _sameAccount(row, expected)).firstOrNull;
    if (fresh == null || !fresh.connected || fresh.unreadable ||
        (bookId != null &&
            (fresh.revision != expected.revision || fresh.link == null))) {
      throw const TrackingFailure(TrackIssue.stale, 'linked');
    }
    return fresh;
  }

  void _failed(int generation, Object error) {
    if (!_current(generation)) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _issue = _failure(error);
      _busy = false;
      if (_issue == TrackIssue.stale || _issue == TrackIssue.credentials) {
        _books = _visible = const [];
      }
    });
  }

  Future<void> _load({bool initial = false}) async {
    if (_busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final account = initial ? _account : await _readAccount();
      if (!_current(generation)) return;
      if (!account.connected || account.unreadable) {
        throw const TrackingFailure(TrackIssue.stale, 'linked');
      }
      final books = await widget.sync.linked(account);
      if (!_current(generation)) return;
      setState(() {
        _account = account;
        _books = books;
        _filter();
        _busy = false;
      });
    } catch (error) {
      _failed(generation, error);
    }
  }

  Future<void> _review(TrackedBook book) async {
    if (_busy || _issue != null || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (_trackingPrivate(context)) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    final session = SecurityScope.maybeOf(context)?.coverSession;
    FocusScope.of(context).unfocus();
    final generation = ++_generation;
    setState(() => _busy = true);
    try {
      // Read the stored match only for the chosen book. A revision change
      // requires a new selection against the updated list.
      final account = await _readAccount(bookId: book.id);
      if (!_current(generation)) return;
      if (ModalRoute.isCurrentOf(context) != true || _trackingPrivate(context) ||
          SecurityScope.maybeOf(context)?.coverSession != session) {
        setState(() => _busy = false);
        return;
      }
      await sheet<bool>(
        context,
        _EditTracking(
          account,
          widget.service,
          TrackingBook(
            id: book.id,
            title: book.title,
            chapter: book.chapter,
            chapterCount: book.chapterCount,
          ),
          key: _editor,
        ),
        enableDrag: false,
      );
      if (!_current(generation)) return;
      // Refresh inside the editor may have advanced the account revision
      // even when the user closed the sheet without sending an update.
      _busy = false;
      await _load();
    } catch (error) {
      _failed(generation, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(_account.tracker.display(s)),
        actions: [
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(Space.page),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          s.trackerConnectedAs(_account.name),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (_account.host case final host? when host.isNotEmpty)
                          Text(host, textDirection: TextDirection.ltr),
                        Text(s.trackerLinked(_account.count)),
                        const SizedBox(height: Space.md),
                        TextField(
                          controller: _search,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.search,
                          onChanged: (_) => _searchChanged(),
                          decoration: InputDecoration(
                            labelText: s.search,
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: s.clearSearch,
                                    icon: const Icon(Icons.clear_rounded),
                                    onPressed: () {
                                      _search.clear();
                                      _searchChanged();
                                    },
                                  ),
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        SizedBox(
                          height: 4,
                          child: _busy ? const LinearProgressIndicator() : null,
                        ),
                        if (_issue case final issue?)
                          ActionTile(
                            icon: Icons.refresh_rounded,
                            title: s.retry,
                            subtitle: _message(s, issue),
                            onTap: _load,
                          )
                        else if (!_busy && _visible.isEmpty)
                          Semantics(
                            liveRegion: true,
                            child: Text(_books.isEmpty
                                ? s.trackingExtraEmpty
                                : s.noResultsFound),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: _visible.length,
                  itemBuilder: (context, index) {
                    final book = _visible[index];
                    return ListTile(
                      key: ValueKey(book.id),
                      title: Text(book.title),
                      subtitle: Text(
                        s.trackerLocalProgress(book.chapter, book.chapterCount),
                      ),
                      trailing: const Icon(Icons.arrow_forward_rounded),
                      onTap: _busy || _issue != null ? null : () => _review(book),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
