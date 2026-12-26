import 'dart:async';

import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';
import '../domain/opds.dart';
import 'epub_transfer_sheet.dart';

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
  final _scroll = ScrollController(keepScrollOffset: false);
  final _history = <({
    String url,
    OpdsPage page,
    double offset,
    String? query,
    double unfilteredOffset,
  })>[];
  List<OpdsEntry> _visible = const [];
  bool _searching = false;
  double _unfilteredOffset = 0;
  int _request = 0;
  int _position = 0;
  SecurityController? _security;
  int? _session;
  bool _sealed = false;
  DialogRoute<bool>? _review;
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
      _sealed || _loading || _importing || _review != null || _completed != null;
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
    if (identical(security, _security)) return;
    _security?.removeListener(_privacyChanged);
    _security = security;
    _security?.addListener(_privacyChanged);
    _privacyChanged(reset: true);
  }

  void _privacyChanged({bool reset = false}) {
    final session = _security?.coverSession;
    final sealed = _security?.sealed == true;
    if (!reset && session == _session && sealed == _sealed) return;
    setState(() {
      _session = session;
      _sealed = sealed;
      _stopBrowse();
      _dismissReview();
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
    _security?.removeListener(_privacyChanged);
    _dismissReview();
    _stopBrowse();
    final transfer = _incoming;
    _incoming = null;
    if (transfer != null && !_stopping) unawaited(_cancel(transfer.cancel));
    _address.dispose();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter() {
    final entries = _page?.entries ?? const <OpdsEntry>[];
    final term = _query.text.trim().toLowerCase();
    _visible = term.isEmpty
        ? entries
        : entries.where((entry) =>
            entry.title.toLowerCase().contains(term) ||
            entry.author.toLowerCase().contains(term) ||
            entry.format.toLowerCase().contains(term)).toList(growable: false);
  }

  void _restoreOffset(double offset) {
    final position = ++_position;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || position != _position || !_scroll.hasClients) return;
      _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble());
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
    if (_sealed) return;
    if (_completed case final book?) {
      Navigator.of(context).pop(book);
      return;
    }
    if (_importing || _review != null) return;
    if (_loading) {
      setState(_stopBrowse);
    } else if (_searching) {
      _toggleSearch();
    } else if (_history.isNotEmpty) {
      final previous = _history.removeLast();
      _show(previous.url, previous.page, previous.offset,
          query: previous.query, unfilteredOffset: previous.unfilteredOffset);
    }
  }

  Future<void> _open(String address) async {
    if (_busy || !_active(_request)) return;
    FocusScope.of(context).unfocus();
    final url = address.trim();
    final request = ++_request;
    setState(() => _loading = true);
    try {
      final catalog = widget.catalog;
      final transfer = _browse = catalog is CancellableOpdsCatalog
          ? catalog.browseRequest(url)
          : null;
      final page = await (transfer?.result ?? catalog.browseOpds(url));
      if (!_active(request) || page == null) return;
      final previous = _page;
      if (previous != null && url != _current) {
        if (_history.length == 12) _history.removeAt(0);
        _history.add((
          url: _current!,
          page: previous,
          offset: _offset,
          query: _searching ? _query.text : null,
          unfilteredOffset: _unfilteredOffset,
        ));
      }
      _show(url, page, 0);
    } catch (_) {
      if (!_active(request)) return;
      setState(() => _failed = url);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } finally {
      if (mounted && request == _request) {
        _browse = null;
        setState(() => _loading = false);
      }
    }
  }

  void _show(String url, OpdsPage page, double offset, {
    String? query,
    double unfilteredOffset = 0,
  }) {
    setState(() {
      _page = page;
      _current = url;
      _address.text = url;
      _searching = query != null;
      _query.text = query ?? '';
      _unfilteredOffset = unfilteredOffset;
      _filter();
      _failed = null;
    });
    _restoreOffset(offset);
  }

  Future<void> _select(OpdsEntry entry) async {
    if (_busy || !_active(_request)) return;
    if (entry.format == 'browse') {
      await _open(entry.url);
      return;
    }
    FocusScope.of(context).unfocus();
    final request = _request;
    final review = DialogRoute<bool>(
      context: context,
      builder: (context) {
        final s = context.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(
            entry.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s.opdsConfirm(entry.format.toUpperCase())),
              const SizedBox(height: Space.md),
              SelectableText(entry.host, textDirection: TextDirection.ltr),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.pop(context, true);
                }
              },
              child: Text(s.download),
            ),
          ],
        );
      },
    );
    setState(() => _review = review);
    final approved = await Navigator.of(context, rootNavigator: true)
        .push(review)
        .whenComplete(() {
          if (mounted && identical(_review, review)) {
            setState(() => _review = null);
          }
        });
    if (approved != true || !_active(request) || _busy) return;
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
        if (_active(request)) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.l10n.cancelled)),
          );
        }
      } else if (_active(request)) {
        Navigator.of(context).pop(book);
      } else {
        // A save may finish after a lock or another route covers us. Let
        // the reader return to that book explicitly when this page resumes.
        _completed = book;
      }
    } catch (error) {
      if (!mounted || !_active(request)) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(importFailureMessage(context.l10n, error, online: true)),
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
    child: _catalog(context),
  );

  Widget _catalog(BuildContext context) {
    final s = context.l10n;
    final page = _page;
    final next = page?.next;
    return PopScope<Book>(
      canPop: !_busy && !_searching && _history.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !_importing,
          title: _searching
              ? TextField(
                  controller: _query,
                  enabled: !_busy,
                  autofocus: _query.text.isEmpty,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) {
                    setState(_filter);
                    _restoreOffset(_query.text.trim().isEmpty ? _unfilteredOffset : 0);
                  },
                  decoration: InputDecoration(
                    hintText: s.search,
                    suffixIcon: _query.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: s.clearSearch,
                            onPressed: _busy ? null : () {
                              _query.clear();
                              setState(_filter);
                              _restoreOffset(_unfilteredOffset);
                            },
                            icon: const Icon(Icons.clear_rounded),
                          ),
                  ),
                )
              : Text(
            page != null && page.title.isNotEmpty ? page.title : s.opdsCatalog,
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
                tooltip: _searching ? s.closeSearch : s.search,
                onPressed: _busy ? null : _toggleSearch,
                icon: Icon(_searching ? Icons.search_off_rounded : Icons.search_rounded),
              ),
            if (!_loading && next != null && !_searching)
              IconButton(
                tooltip: s.nextPage,
                onPressed: _busy ? null : () => _open(next),
                icon: const Icon(Icons.arrow_forward_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_loading || _importing) const LoadingBar(),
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
                  title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: TextButton(onPressed: _back, child: Text(s.open)),
                ),
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount:
                      1 + _visible.length + (next == null ? 0 : 1),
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
                              onSubmitted: _open,
                              decoration: InputDecoration(
                                labelText: s.opdsAddress,
                                suffixIcon: IconButton(
                                  tooltip: s.open,
                                  onPressed: _busy
                                      ? null
                                      : () => _open(_address.text),
                                  icon: const Icon(Icons.arrow_forward_rounded),
                                ),
                              ),
                            ),
                            const SizedBox(height: Space.md),
                            Text(s.opdsHint),
                            if (_failed != null) ...[
                              Text(s.opdsFailed),
                              TextButton(
                                onPressed: _busy ? null : () => _open(_failed!),
                                child: Text(s.retry),
                              ),
                            ] else if (page != null && page.entries.isEmpty)
                              Text(s.opdsEmpty)
                            else if (_searching && _visible.isEmpty)
                              Semantics(liveRegion: true, child: Text(s.noResultsFound)),
                          ],
                        ),
                      );
                    }
                    if (index > _visible.length) {
                      return TextButton(
                        onPressed: _busy ? null : () => _open(next!),
                        child: Text(s.nextPage),
                      );
                    }
                    final entry = _visible[index - 1];
                    final browse = entry.format == 'browse';
                    return ListTile(
                      enabled: !_busy,
                      leading: Icon(
                        browse ? Icons.folder_outlined : Icons.book_outlined,
                      ),
                      title: Text(
                        entry.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          if (entry.author.isNotEmpty) entry.author,
                          if (!browse) entry.format.toUpperCase(),
                          entry.host,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Icon(
                        browse ? Icons.chevron_right : Icons.download_outlined,
                      ),
                      onTap: _busy ? null : () => _select(entry),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
