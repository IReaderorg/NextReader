import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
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
  bool _confirming = false;
  Book? _completed;
  OpdsPage? _page;
  String? _current;
  String? _failed;
  bool _loading = false;
  bool _importing = false;
  bool get _busy => _loading || _importing || _confirming || _completed != null;
  double get _offset => _scroll.hasClients ? _scroll.offset : 0;

  @override
  void dispose() {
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
    if (_completed case final book?) {
      Navigator.of(context).pop(book);
      return;
    }
    if (_importing || _confirming) return;
    if (_loading) {
      // The repository owns the transport. Ignore any late page or failure.
      _request++;
      setState(() => _loading = false);
    } else if (_searching) {
      _toggleSearch();
    } else if (_history.isNotEmpty) {
      final previous = _history.removeLast();
      _show(previous.url, previous.page, previous.offset,
          query: previous.query, unfilteredOffset: previous.unfilteredOffset);
    }
  }

  Future<void> _open(String address) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final url = address.trim();
    final request = ++_request;
    setState(() {
      _failed = null;
      _loading = true;
    });
    try {
      final page = await widget.catalog.browseOpds(url);
      if (!mounted || request != _request) return;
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
      if (!mounted || request != _request) return;
      setState(() => _failed = url);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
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
    if (_busy) return;
    if (entry.format == 'browse') {
      await _open(entry.url);
      return;
    }
    final request = _request;
    setState(() => _confirming = true);
    final approved = await showDialog<bool>(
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
    ).whenComplete(() {
      _confirming = false;
      if (mounted) setState(() {});
    });
    if (!mounted || approved != true || _busy || request != _request ||
        ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _importing = true);
    try {
      final book = await widget.catalog.importOpds(entry);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(book);
      } else if (mounted) {
        setState(() {
          _completed = book;
          _importing = false;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _importing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(importFailureMessage(context.l10n, error, online: true))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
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
            if (page != null && page.entries.isNotEmpty)
              IconButton(
                tooltip: _searching ? s.closeSearch : s.search,
                onPressed: _busy ? null : _toggleSearch,
                icon: Icon(_searching ? Icons.search_off_rounded : Icons.search_rounded),
              ),
            if (next != null && !_searching)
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
