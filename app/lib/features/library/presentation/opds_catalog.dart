import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../security/security_controller.dart';
import '../domain/library.dart';
import '../domain/opds.dart';
import 'epub_transfer_sheet.dart';

part 'opds_review.dart';
part 'opds_saved.dart';

Future<Book?> showOpdsCatalog(BuildContext context, OpdsCatalog catalog) =>
    Navigator.of(context)
        .push<Book>(MaterialPageRoute(builder: (_) => _Browser(catalog)));

class _Browser extends StatefulWidget {
  const _Browser(this.catalog);
  final OpdsCatalog catalog;

  @override
  State<_Browser> createState() => _BrowserState();
}

class _BrowserState extends State<_Browser> {
  final _address = TextEditingController();
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _history =
      <
        ({
          String url,
          OpdsPage page,
          double offset,
          String? query,
          String? format,
          double unfilteredOffset,
        })
      >[];
  List<OpdsEntry> _visible = const [];
  Set<String> _formats = const {};
  String? _format;
  int _view = 0;
  bool _searching = false;
  double _unfilteredOffset = 0;
  int _request = 0;
  int _position = 0;
  SecurityController? _security;
  ReadingPreferences? _settings;
  bool _incognito = true;
  bool _usedSavedAddress = false;
  bool _unsupported = false;
  int? _session;
  bool _sealed = false;
  DialogRoute<dynamic>? _review;
  OpdsRequest<OpdsPage>? _browse;
  OpdsRequest<Book>? _incoming;
  bool _stopping = false, _stopFailed = false;
  Book? _completed;
  OpdsPage? _page;
  String? _current;
  String? _failed;
  bool _loading = false;
  bool _importing = false;
  bool get _busy =>
      _sealed ||
      _loading ||
      _importing ||
      _review != null ||
      _completed != null;
  double get _offset => _scroll.hasClients ? _scroll.offset : 0;

  bool _active(int request) =>
      mounted &&
      request == _request &&
      !_sealed &&
      _security?.sealed != true &&
      _session == _security?.coverSession &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    if (identical(security, _security) && identical(settings, _settings)) {
      return;
    }
    _settings?.removeListener(_privacyChanged);
    _settings = settings;
    _settings?.addListener(_privacyChanged);
    _security?.removeListener(_privacyChanged);
    _security = security;
    _security?.addListener(_privacyChanged);
    _privacyChanged(reset: true);
  }

  void _privacyChanged({bool reset = false}) {
    final session = _security?.coverSession;
    final sealed = _security?.sealed == true;
    final incognito = _settings?.incognito ?? true;
    if (!reset &&
        session == _session &&
        sealed == _sealed &&
        incognito == _incognito) {
      return;
    }
    setState(() {
      _session = session;
      _sealed = sealed;
      _incognito = incognito;
      _stopBrowse();
      _dismissReview();
      if (incognito && _usedSavedAddress) {
        // A filled address may also be in the current page or Back stack.
        _usedSavedAddress = false;
        _history.clear();
        _address.clear();
        _current = _failed = null;
        _page = null;
        _searching = false;
        _query.clear();
        _formats = const {};
        _format = null;
        _filter();
        _position++;
      }
    });
    _stopImport();
  }

  void _dismissReview() {
    final review = _review;
    _review = null;
    if (review == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (review.isActive) review.navigator?.removeRoute(review);
    });
  }

  void _stopBrowse() {
    _request++;
    final transfer = _browse;
    _browse = null;
    _loading = false;
    if (transfer != null) unawaited(_cancel(transfer.cancel));
  }

  void _stopImport() {
    final transfer = _incoming;
    if (transfer == null || _stopping) return;
    // Keep the import slot until its result arrives. An acknowledged stop
    // can still race a successful transaction.
    setState(() => _stopping = true);
    unawaited(_cancel(transfer.cancel));
  }

  Future<void> _cancel(Future<void> Function() stop) async {
    try {
      await stop();
    } catch (_) {
      // Abandoned pages are already detached. An import still has a reader
      // waiting for its final outcome, even when cancellation failed.
      if (mounted && identical(stop, _incoming?.cancel)) {
        setState(() => _stopFailed = true);
      }
    }
  }

  @override
  void dispose() {
    _settings?.removeListener(_privacyChanged);
    _security?.removeListener(_privacyChanged);
    _dismissReview();
    _stopBrowse();
    final transfer = _incoming;
    _incoming = null;
    if (transfer != null && !_stopping) unawaited(_cancel(transfer.cancel));
    _address.dispose();
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter() {
    _view++;
    _failed = null;
    final entries = _page?.entries ?? const <OpdsEntry>[];
    final term = _query.text.trim().toLowerCase();
    final format = _format;
    _visible = term.isEmpty && format == null
        ? entries
        : entries
              .where(
                (entry) =>
                    (format == null || entry.format.toLowerCase() == format) &&
                    (term.isEmpty ||
                        entry.title.toLowerCase().contains(term) ||
                        entry.author.toLowerCase().contains(term) ||
                        entry.format.toLowerCase().contains(term)),
              )
              .toList(growable: false);
  }

  void _selectFormat(String choice, int view, int request) {
    if (_busy ||
        !_active(request) ||
        view != _view ||
        choice.isNotEmpty && !_formats.contains(choice)) {
      return;
    }
    final next = choice.isEmpty ? null : choice;
    if (_format == next) return;
    setState(() {
      _format = next;
      _unfilteredOffset = 0;
      _filter();
    });
    _restoreOffset(0);
  }

  void _restoreOffset(double offset) {
    final position = ++_position;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || position != _position || !_scroll.hasClients || _sealed) {
        return;
      }
      // The first viewport only estimates the extent of mixed-height rows.
      // Let the list correct the saved offset when it lays out the target.
      _scroll.jumpTo(offset < 0 ? 0 : offset);
    });
  }

  void _toggleSearch() {
    if (_busy) return;
    if (!_searching) {
      _unfilteredOffset = _offset;
      setState(() => _searching = true);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = false;
      _query.clear();
      _filter();
    });
    _restoreOffset(_unfilteredOffset);
  }

  void _back() {
    if (!_active(_request)) return;
    if (_completed case final book?) {
      Navigator.of(context).pop(book);
      return;
    }
    if (_importing || _review != null) return;
    if (_loading) {
      setState(_stopBrowse);
    } else if (_failed != null && _page != null) {
      setState(() => _failed = null);
    } else if (_searching) {
      _toggleSearch();
    } else if (_history.isNotEmpty) {
      _returnTo(_history.length - 1);
    }
  }

  void _returnTo(int index) {
    final previous = _history[index];
    _history.removeRange(index, _history.length);
    _request++;
    _show(
      previous.url,
      previous.page,
      previous.offset,
      query: previous.query,
      format: previous.format,
      unfilteredOffset: previous.unfilteredOffset,
    );
  }

  bool _visited(String url) =>
      url.trim() == _current || _history.any((p) => p.url == url.trim());

  Future<void> _savedCatalogs(int request) async {
    final catalog = widget.catalog;
    if (catalog is! SavedOpdsCatalogs ||
        _busy ||
        !_active(request) ||
        _settings?.incognito != false ||
        _security?.busy == true ||
        _unsupported) {
      return;
    }
    FocusScope.of(context).unfocus();
    final draft = _address.text;
    final loaded = _page != null && _failed == null && draft.trim() == _current
        ? _current
        : null;
    final owner = ModalRoute.of(context);
    late final DialogRoute<String> review;
    bool current() =>
        mounted &&
        request == _request &&
        owner?.isActive == true &&
        identical(widget.catalog, catalog) &&
        identical(_review, review) &&
        _settings?.incognito == false &&
        _security?.sealed != true &&
        _session == _security?.coverSession;
    review = DialogRoute<String>(
      context: context,
      builder: (_) => _SavedCatalogs(
        store: catalog as SavedOpdsCatalogs,
        loaded: loaded,
        current: current,
        onUnsupported: () => _unsupported = true,
        onSaveRequested: () => _usedSavedAddress = true,
      ),
    );
    setState(() => _review = review);
    final chosen = await Navigator.of(context, rootNavigator: true)
        .push(review)
        .whenComplete(() {
          if (mounted && identical(_review, review)) {
            setState(() => _review = null);
          }
        });
    if (!mounted ||
        chosen == null ||
        request != _request ||
        _busy ||
        owner?.isCurrent != true ||
        _settings?.incognito != false ||
        _security?.busy == true ||
        _security?.sealed == true ||
        _session != _security?.coverSession ||
        !identical(widget.catalog, catalog) ||
        draft != _address.text) {
      return;
    }
    // Filling the field is not a request to browse or change the current page.
    setState(() {
      _usedSavedAddress = true;
      _failed = null;
      _address.value = TextEditingValue(
        text: chosen,
        selection: TextSelection.collapsed(offset: chosen.length),
      );
    });
  }

  Future<void> _open(String address) async {
    if (_busy || !_active(_request)) return;
    FocusScope.of(context).unfocus();
    final url = address.trim();
    final samePage = url == _current;
    final startOffset = _offset;
    final position = _position;
    final request = ++_request;
    setState(() {
      _failed = null;
      _loading = true;
    });
    try {
      final catalog = widget.catalog;
      final transfer = _browse = catalog is CancellableOpdsCatalog
          ? catalog.browseRequest(url)
          : null;
      final page = await (transfer?.result ?? catalog.browseOpds(url));
      if (!_active(request) || page == null) return;
      // The current results remain scrollable during a slow page request.
      final offset = position == _position ? startOffset : _offset;
      final previous = _page;
      if (previous != null && !samePage) {
        if (_history.length == 12) _history.removeAt(0);
        _history.add((
          url: _current!,
          page: previous,
          offset: offset,
          query: _searching ? _query.text : null,
          format: _format,
          unfilteredOffset: _unfilteredOffset,
        ));
      }
      _show(
        url,
        page,
        samePage ? offset : 0,
        query: samePage && _searching ? _query.text : null,
        format: samePage ? _format : null,
        unfilteredOffset: samePage ? _unfilteredOffset : 0,
      );
    } catch (_) {
      if (!_active(request)) return;
      setState(() => _failed = url);
    } finally {
      if (mounted && request == _request) {
        _browse = null;
        setState(() => _loading = false);
      }
    }
  }

  void _show(
    String url,
    OpdsPage page,
    double offset, {
    String? query,
    String? format,
    double unfilteredOffset = 0,
  }) {
    final formats = {
      for (final entry in page.entries)
        if (entry.format != 'browse' && entry.format.isNotEmpty)
          entry.format.toLowerCase(),
    };
    setState(() {
      _page = page;
      _formats = formats;
      _format = formats.length > 1 && formats.contains(format) ? format : null;
      _current = url;
      _address.text = url;
      _searching = query != null;
      _query.text = query ?? '';
      _unfilteredOffset = _format == format ? unfilteredOffset : 0;
      _filter();
    });
    _restoreOffset(_format == format ? offset : 0);
  }

  Future<void> _select(OpdsEntry entry, int view, int owner) async {
    if (_busy || !_active(owner) || view != _view) return;
    if (entry.format == 'browse') {
      final url = entry.url.trim();
      if (url == _current) return;
      final previous = _history.lastIndexWhere((p) => p.url == url);
      if (previous >= 0) {
        _returnTo(previous);
      } else {
        await _open(url);
      }
      return;
    }
    final offset = _offset;
    final position = _position;
    FocusScope.of(context).unfocus();
    final request = ++_request;
    bool current() => _active(request) && view == _view;
    void restore() {
      if (current() && position == _position) _restoreOffset(offset);
    }

    final review = DialogRoute<bool>(
      context: context,
      builder: (_) => _OpdsReview(entry: entry),
    );
    setState(() {
      _failed = null;
      _review = review;
    });
    final approved = await Navigator.of(context, rootNavigator: true)
        .push(review)
        .whenComplete(() {
          if (mounted && identical(_review, review)) {
            setState(() => _review = null);
          }
        });
    if (!current() || _busy) return;
    if (approved != true) {
      restore();
      return;
    }
    setState(() {
      _importing = true;
      _stopping = _stopFailed = false;
    });
    try {
      final catalog = widget.catalog;
      final transfer = _incoming = catalog is CancellableOpdsCatalog
          ? catalog.importRequest(entry)
          : null;
      final book = await (transfer?.result ?? catalog.importOpds(entry));
      if (!mounted) return;
      if (book == null) {
        if (current()) {
          restore();
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(context.l10n.cancelled)));
        }
      } else if (current()) {
        Navigator.of(context).pop(book);
      } else {
        // A save may finish after a lock or another route covers us. Let
        // the reader return to that book explicitly when this page resumes.
        _completed = book;
      }
    } catch (error) {
      if (!mounted || !current()) return;
      restore();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            importFailureMessage(context.l10n, error, online: true),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _incoming = null;
          _importing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Visibility(
    visible: !_sealed,
    maintainState: true,
    child: CallbackShortcuts(
      bindings: {
        if (!_busy && _page?.entries.isNotEmpty == true) ...{
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): _find,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _find,
        },
        if (!_importing && _review == null && _completed == null)
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): () {
            if (_active(_request)) unawaited(Navigator.of(context).maybePop());
          },
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: _catalog(context),
      ),
    ),
  );

  void _find() {
    if (_busy || !_active(_request)) return;
    if (!_searching) {
      _toggleSearch();
      return;
    }
    _searchFocus.requestFocus();
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
  }

  Widget _catalog(BuildContext context) {
    final s = context.l10n;
    final page = _page;
    final visible = _visible;
    final view = _view;
    final request = _request;
    final next = page?.next?.trim() ?? '';
    final hasNext = next.isNotEmpty;
    final loop = hasNext && _visited(next);
    void goNext() {
      if (hasNext && !loop && view == _view && _active(request)) {
        unawaited(_open(next));
      }
    }

    return PopScope<Book>(
      canPop:
          !_busy &&
          !_searching &&
          _history.isEmpty &&
          (_failed == null || page == null),
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !_importing,
          title: _searching
              ? TextField(
                  controller: _query,
                  focusNode: _searchFocus,
                  enabled: !_busy,
                  autofocus: _query.text.isEmpty,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) {
                    setState(_filter);
                    _restoreOffset(
                      _query.text.trim().isEmpty ? _unfilteredOffset : 0,
                    );
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.bookFlowOpdsSearchPage,
                    suffixIcon: _query.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: s.clearSearch,
                            onPressed: _busy
                                ? null
                                : () {
                                    _query.clear();
                                    setState(_filter);
                                    _restoreOffset(_unfilteredOffset);
                                  },
                            icon: const Icon(Icons.clear_rounded),
                          ),
                  ),
                )
              : Text(
                  page != null && page.title.isNotEmpty
                      ? page.title
                      : s.opdsCatalog,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          actions: [
            if (_loading && _browse != null)
              IconButton(
                tooltip: s.cancel,
                onPressed: _back,
                icon: const Icon(Icons.stop_rounded),
              ),
            if (!_loading && page != null && page.entries.isNotEmpty)
              IconButton(
                tooltip: _searching ? s.closeSearch : s.bookFlowOpdsSearchPage,
                onPressed: _busy ? null : _toggleSearch,
                icon: Icon(
                  _searching ? Icons.search_off_rounded : Icons.search_rounded,
                ),
              ),
            if (_formats.length > 1)
              PopupMenuButton<String>(
                tooltip: s.bookFlowOpdsFormat,
                enabled: !_busy,
                initialValue: _format ?? '',
                onSelected: (choice) => _selectFormat(choice, view, request),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(
                    value: '',
                    checked: _format == null,
                    child: Text(s.bookFlowOpdsAllFormats),
                  ),
                  for (final format in _formats)
                    CheckedPopupMenuItem(
                      value: format,
                      checked: _format == format,
                      child: Text(
                        format.toUpperCase(),
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                ],
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: Space.target,
                    minHeight: Space.target,
                    maxWidth: 96,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: _format == null
                        ? const Icon(Icons.filter_list_rounded)
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  _format!.toUpperCase(),
                                  textDirection: TextDirection.ltr,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelLarge
                                      ?.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                      ),
                                ),
                              ),
                              const Icon(Icons.arrow_drop_down_rounded),
                            ],
                          ),
                  ),
                ),
              ),
            if (!_loading && hasNext && !loop && !_searching)
              IconButton(
                tooltip: s.nextPage,
                onPressed: _busy ? null : goNext,
                icon: const Icon(Icons.arrow_forward_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, bounds) => Column(
              children: [
                if (_loading || _importing) const LoadingBar(),
                if (_failed case final failed?)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: bounds.maxHeight * .4,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      padding: Space.gutter,
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(s.opdsFailed),
                            ),
                          ),
                          IconButton(
                            tooltip: s.retry,
                            icon: const Icon(Icons.refresh_rounded),
                            onPressed: _busy
                                ? null
                                : () {
                                    if (_active(request) &&
                                        view == _view &&
                                        failed == _failed) {
                                      unawaited(_open(failed));
                                    }
                                  },
                          ),
                          IconButton(
                            tooltip: s.close,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: _busy
                                ? null
                                : () {
                                    if (_active(request) && failed == _failed) {
                                      setState(() => _failed = null);
                                    }
                                  },
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_importing && _incoming != null)
                  Padding(
                    padding: Space.gutter,
                    child: Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              _stopFailed
                                  ? s.opdsCancelFailed
                                  : _stopping
                                  ? s.opdsStopping
                                  : s.opdsImporting,
                            ),
                          ),
                        ),
                        if (!_stopping)
                          IconButton(
                            tooltip: s.cancelDownload,
                            onPressed: _stopImport,
                            icon: const Icon(Icons.stop_rounded),
                          ),
                      ],
                    ),
                  ),
                if (_completed case final book?)
                  ListTile(
                    title: Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: TextButton(onPressed: _back, child: Text(s.open)),
                  ),
                Expanded(
                  child: NotificationListener<UserScrollNotification>(
                    onNotification: (event) {
                      if (event.depth == 0) _position++;
                      return false;
                    },
                    child: ListView.builder(
                      controller: _scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: 1 + visible.length + (hasNext ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TextField(
                                  controller: _address,
                                  enabled: !_busy,
                                  keyboardType: TextInputType.url,
                                  textInputAction: TextInputAction.go,
                                  textDirection: TextDirection.ltr,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  enableIMEPersonalizedLearning: false,
                                  onChanged: (_) {
                                    if (_failed != null) {
                                      setState(() => _failed = null);
                                    }
                                  },
                                  onSubmitted: _open,
                                  decoration: InputDecoration(
                                    labelText: s.opdsAddress,
                                    suffixIcon: IconButton(
                                      tooltip: s.open,
                                      onPressed: _busy
                                          ? null
                                          : () => _open(_address.text),
                                      icon: const Icon(
                                        Icons.arrow_forward_rounded,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: Space.md),
                                Text(s.opdsHint),
                                if (!_incognito &&
                                    !_unsupported &&
                                    widget.catalog is SavedOpdsCatalogs)
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: TextButton.icon(
                                      icon: const Icon(
                                        Icons.bookmarks_outlined,
                                      ),
                                      label: Text(s.bookFlowOpdsSaved),
                                      onPressed:
                                          _busy || _security?.busy == true
                                          ? null
                                          : () => _savedCatalogs(request),
                                    ),
                                  ),
                                if (page != null && page.entries.isEmpty)
                                  Text(s.opdsEmpty)
                                else if ((_searching || _format != null) &&
                                    visible.isEmpty)
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(s.noResultsFound),
                                  ),
                              ],
                            ),
                          );
                        }
                        if (index > visible.length) {
                          if (loop) {
                            return Padding(
                              padding: Space.sheet,
                              child: Text(
                                s.bookFlowOpdsLoop,
                                textAlign: TextAlign.center,
                              ),
                            );
                          }
                          return TextButton(
                            onPressed: _busy ? null : goNext,
                            child: Text(s.nextPage),
                          );
                        }
                        final entry = visible[index - 1];
                        final browse = entry.format == 'browse';
                        return ListTile(
                          key: ValueKey((view, index)),
                          enabled:
                              !_busy &&
                              !(browse && entry.url.trim() == _current),
                          leading: Icon(
                            browse
                                ? Icons.folder_outlined
                                : Icons.book_outlined,
                          ),
                          title: Text(
                            entry.title,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (!browse) entry.format.toUpperCase(),
                              '\u2066${entry.host}\u2069',
                              if (entry.author.isNotEmpty) entry.author,
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Icon(
                            browse
                                ? Icons.chevron_right
                                : Icons.download_outlined,
                          ),
                          onTap: _busy || browse && entry.url.trim() == _current
                              ? null
                              : () => _select(entry, view, request),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
