part of 'tracking_page.dart';

class _TrackedBooksPage extends StatefulWidget {
  const _TrackedBooksPage({
    super.key,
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
  GlobalKey<_EditTrackingState>? _editor;
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  late TrackerInfo _account;
  List<TrackedBook> _books = const [];
  List<TrackedBook> _visible = const [];
  TrackIssue? _issue;
  bool _busy = false;
  int _generation = 0;
  final _selected = <int, TrackedBook>{};
  bool _selecting = false;
  bool _stopping = false;
  ({int confirmed, int total})? _sending;
  _ProgressReport? _report;
  ModalRoute<dynamic>? _approval;
  Record? _selectionOwner;

  Record get _owner {
    final security = SecurityScope.maybeOf(context);
    return (security, security?.coverSession, ReadingScope.maybeOf(context));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_selecting &&
        (_selectionOwner != _owner ||
            _trackingPrivate(context) ||
            _sending != null && ModalRoute.isCurrentOf(context) != true)) {
      _stopSelection();
    }
  }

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
    final changed =
        !identical(oldWidget.service, widget.service) ||
        !identical(oldWidget.sync, widget.sync) ||
        !_sameAccount(old, next);
    if (!changed &&
        old.revision == next.revision &&
        old.connected == next.connected &&
        old.unreadable == next.unreadable) {
      return;
    }
    _clearSelection();
    _report = null;
    if (changed || !next.connected || next.unreadable) {
      _retireEditor();
      _search.clear();
      _books = _visible = const [];
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } else if (old.revision != next.revision) {
      final editor = _editor?.currentState;
      if (editor == null) {
        _retireEditor();
      } else {
        editor._accountChanged(next);
      }
    }
    _account = next;
    _busy = false;
    _load(initial: true);
  }

  void _retireEditor() {
    final key = _editor;
    if (key == null) return;
    _editor = null;
    final editor = key.currentState;
    if (editor != null) {
      editor._expire();
    } else {
      // The route may have been pushed without building the sheet yet.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        key.currentState?._expire();
      });
    }
  }

  void _expire() {
    ++_generation;
    _clearSelection();
    _retireEditor();
  }

  @override
  void dispose() {
    _expire();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    _visible = query.isEmpty
        ? _books
        : _books
              .where((book) => book.title.toLowerCase().contains(query))
              .toList(growable: false);
  }

  void _searchChanged() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(_filter);
  }

  bool _current(int generation) => mounted && generation == _generation;

  void _dismissApproval() {
    final route = _approval;
    _approval = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _clearSelection() {
    _dismissApproval();
    _selected.clear();
    _selectionOwner = null;
    _selecting = _stopping = false;
    _sending = null;
  }

  void _stopSelection() {
    if (_sending != null) {
      // The active request may already have reached the tracker.
      _stopping = true;
      return;
    }
    if (_busy) {
      _generation++;
      _busy = false;
    }
    _clearSelection();
  }

  void _selectProgress() {
    if (_busy ||
        _issue != null ||
        _selecting ||
        widget.sync is! TrackerProgressSync ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (_trackingPrivate(context)) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    setState(() {
      _selectionOwner = _owner;
      _selecting = true;
      _report = null;
    });
  }

  void _choose(TrackedBook book, bool? selected) {
    if (!_selecting ||
        _busy ||
        _trackingPrivate(context) ||
        _selectionOwner != _owner ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      if (selected == true && _selected.length < _progressLimit) {
        _selected[book.id] = book;
      } else if (selected == false) {
        _selected.remove(book.id);
      }
    });
  }

  Future<void> _reviewProgress() async {
    final sync = widget.sync;
    if (sync is! TrackerProgressSync ||
        !_selecting ||
        _busy ||
        _selected.isEmpty ||
        _selected.length > _progressLimit ||
        _issue != null ||
        _trackingPrivate(context) ||
        _selectionOwner != _owner ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final progress = sync as TrackerProgressSync;
    final account = _account;
    final route = ModalRoute.of(context);
    final generation = ++_generation;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final settings = ReadingScope.maybeOf(context);
    final chosen = Map<int, TrackedBook>.of(_selected);
    bool interrupted = false;
    void interrupt() {
      interrupted = true;
      if (_current(generation)) _dismissApproval();
    }

    void privacyChanged() {
      if (security?.sealed == true ||
          security?.session.adultLocked == true ||
          security?.coverSession != session ||
          settings?.incognito == true) {
        interrupt();
      }
    }

    bool current() =>
        _current(generation) &&
        !interrupted &&
        !_stopping &&
        _selecting &&
        identical(sync, widget.sync) &&
        identical(account, _account) &&
        route?.isCurrent == true &&
        _selectionOwner == _owner &&
        !_trackingPrivate(context) &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.detached;

    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final privacy = Listenable.merge([security, settings])
      ..addListener(privacyChanged);
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.detached) interrupt();
      },
    );
    var confirmed = 0;
    var total = 0;
    String? unconfirmed;
    TrackIssue? failure;
    try {
      if (!current()) return;
      final items = List<TrackerProgressItem>.unmodifiable(
        await progress.reviewProgress(account, List.unmodifiable(chosen.keys)),
      );
      if (!mounted || !current()) return;
      final seen = <int>{};
      if (items.length != chosen.length ||
          items.any(
            (item) =>
                !seen.add(item.book.id) ||
                chosen[item.book.id] != item.book ||
                item.state == TrackerProgressState.ready &&
                    item.previous == null,
          )) {
        throw const TrackingFailure(TrackIssue.stale, 'reviewProgress');
      }
      final ready = items
          .where((item) => item.state == TrackerProgressState.ready)
          .toList(growable: false);
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) {
          final prompt = ModalRoute.of(context);
          if (!_current(generation) || interrupted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (prompt != null && prompt.isActive) {
                prompt.navigator?.removeRoute(prompt);
              }
            });
            return const SizedBox.shrink();
          }
          _approval = prompt;
          return _ProgressApproval(account, items, ready.length);
        },
      );
      if (_current(generation)) _approval = null;
      if (approved != true || ready.isEmpty || !current()) return;
      total = ready.length;
      var revision = account.revision;
      setState(() => _sending = (confirmed: 0, total: total));
      for (final item in ready) {
        if (!current()) break;
        unconfirmed = item.book.title;
        final next = await progress.sendProgress(
          account.tracker,
          revision,
          item,
        );
        if (next.isEmpty || next == revision) {
          throw const TrackingFailure(
            TrackIssue.invalidResponse,
            'sendProgress',
          );
        }
        revision = next;
        unconfirmed = null;
        confirmed++;
        if (!current() || confirmed == total) break;
        setState(() => _sending = (confirmed: confirmed, total: total));
        // Let Back or Stop take effect before dispatching the next book.
        await WidgetsBinding.instance.endOfFrame;
      }
    } catch (error) {
      failure = _failure(error);
    } finally {
      lifecycle.dispose();
      privacy.removeListener(privacyChanged);
      if (_current(generation)) {
        final reload = total > 0 || failure != null;
        setState(() {
          _busy = false;
          if (reload || interrupted) _clearSelection();
          if (reload) {
            _report = (
              confirmed: confirmed,
              total: total,
              unconfirmed: unconfirmed,
              issue: failure,
            );
          }
        });
        if (reload) {
          if (_scroll.hasClients) _scroll.jumpTo(0);
          await _load();
        }
      }
    }
  }

  Future<TrackerInfo> _readAccount({int? bookId}) async {
    final expected = _account;
    final rows = await widget.service.accounts(bookId: bookId);
    final fresh = rows.where((row) => _sameAccount(row, expected)).firstOrNull;
    if (fresh == null ||
        !fresh.connected ||
        fresh.unreadable ||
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
      final editor = _editor?.currentState;
      if (editor != null) {
        final next = books.where((b) => b.id == editor._book.id).firstOrNull;
        if (next == null) {
          _retireEditor();
        } else {
          editor._bookChanged(next);
        }
      }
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
    if (_busy ||
        _selecting ||
        _issue != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (_trackingPrivate(context)) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    final owner = _owner;
    FocusScope.of(context).unfocus();
    final generation = ++_generation;
    final key = GlobalKey<_EditTrackingState>();
    _editor = key;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    void interrupt() {
      if (identical(_editor, key) &&
          (security?.sealed == true ||
              security?.session.adultLocked == true ||
              reading?.incognito == true)) {
        _retireEditor();
      }
    }

    // A brief private interval during the local lookup also revokes the tap.
    final privacy = Listenable.merge([security, reading])
      ..addListener(interrupt);
    setState(() => _busy = true);
    try {
      // Read the stored match only for the chosen book. A revision change
      // requires a new selection against the updated list.
      final account = await _readAccount(bookId: book.id);
      if (!mounted || !_current(generation)) return;
      if (!identical(_editor, key) ||
          ModalRoute.isCurrentOf(context) != true ||
          _trackingPrivate(context) ||
          _owner != owner) {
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
          key: key,
        ),
        enableDrag: false,
      );
      if (!mounted || !identical(_editor, key)) return;
      _editor = null;
      // Refresh inside the editor may have advanced the account revision
      // even when the user closed the sheet without sending an update.
      _busy = false;
      await _load();
    } catch (error) {
      if (identical(_editor, key)) _failed(generation, error);
    } finally {
      privacy.removeListener(interrupt);
      if (identical(_editor, key)) _editor = null;
      if (_current(generation) && _busy) setState(() => _busy = false);
    }
  }

  Widget _progressBar(AppStrings s) {
    final sending = _sending;
    final query = _search.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? _selected.length
        : _selected.values
              .where((book) => book.title.toLowerCase().contains(query))
              .length;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.page,
          vertical: Space.sm,
        ),
        child: OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: Space.sm,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                sending == null
                    ? s.bookFlowSelectionScope(_selected.length, visible)
                    : s.trackingExtraConfirmed(
                        sending.confirmed,
                        sending.total,
                      ),
              ),
            ),
            if (sending == null)
              FilledButton.icon(
                onPressed: _busy || _selected.isEmpty ? null : _reviewProgress,
                icon: const Icon(Icons.sync_rounded),
                label: Text(s.trackingExtraReviewProgress),
              )
            else
              OutlinedButton(
                onPressed: _stopping ? null : () => setState(_stopSelection),
                child: Text(s.trackingExtraStop),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    // The list stays busy to prevent duplicate actions while a review is open.
    final showProgress = _busy && ModalRoute.isCurrentOf(context) == true;
    final page = Scaffold(
      appBar: AppBar(
        leading: _selecting && _sending == null
            ? CloseButton(onPressed: () => setState(_stopSelection))
            : null,
        title: Text(_account.tracker.display(s)),
        actions: [
          if (!_selecting)
            IconButton(
              tooltip: s.refresh,
              onPressed: _busy ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      bottomNavigationBar: _selecting ? _progressBar(s) : null,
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
                        if (_report case final report?
                            when !_trackingPrivate(context)) ...[
                          const SizedBox(height: Space.md),
                          Semantics(
                            liveRegion: true,
                            child: Text(_progressSummary(s, report)),
                          ),
                        ],
                        if (widget.sync is TrackerProgressSync &&
                            _books.isNotEmpty &&
                            _issue == null) ...[
                          const SizedBox(height: Space.md),
                          if (_selecting)
                            Text(s.trackingExtraSelectionLimit(_progressLimit))
                          else
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _selectProgress,
                              icon: const Icon(Icons.checklist_rounded),
                              label: Text(s.trackingExtraSelectProgress),
                            ),
                        ],
                        const SizedBox(height: Space.md),
                        TextField(
                          controller: _search,
                          enabled: !_selecting || !_busy,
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
                          child: showProgress
                              ? const LinearProgressIndicator()
                              : null,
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
                            child: Text(
                              _books.isEmpty
                                  ? s.trackingExtraEmpty
                                  : s.noResultsFound,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: _visible.length,
                  itemBuilder: (context, index) {
                    final book = _visible[index];
                    final title = Text(book.title);
                    final subtitle = Text(
                      s.trackerLocalProgress(book.chapter, book.chapterCount),
                    );
                    if (_selecting) {
                      final selected = _selected.containsKey(book.id);
                      return CheckboxListTile(
                        key: ValueKey(book.id),
                        title: title,
                        subtitle: subtitle,
                        value: selected,
                        onChanged:
                            _busy ||
                                !selected && _selected.length >= _progressLimit
                            ? null
                            : (value) => _choose(book, value),
                      );
                    }
                    return ListTile(
                      key: ValueKey(book.id),
                      title: title,
                      subtitle: subtitle,
                      trailing: const Icon(Icons.arrow_forward_rounded),
                      onTap: _busy || _issue != null
                          ? null
                          : () => _review(book),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return PopScope<void>(
      canPop: !_selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _selecting) setState(_stopSelection);
      },
      child: page,
    );
  }
}
