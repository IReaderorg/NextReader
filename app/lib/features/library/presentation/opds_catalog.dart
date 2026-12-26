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
  final _scroll = ScrollController();
  final _history = <({String url, OpdsPage page, double offset})>[];
  OpdsPage? _page;
  String? _current;
  String? _failed;
  bool _loading = false;
  bool _importing = false;
  bool get _busy => _loading || _importing;

  @override
  void dispose() {
    _address.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _open(String address) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final url = address.trim();
    setState(() {
      _failed = null;
      _loading = true;
    });
    try {
      final page = await widget.catalog.browseOpds(url);
      if (!mounted) return;
      final previous = _page;
      if (previous != null && url != _current) {
        if (_history.length == 12) _history.removeAt(0);
        _history.add((
          url: _current!,
          page: previous,
          offset: _scroll.hasClients ? _scroll.offset : 0.0,
        ));
      }
      _show(url, page, 0);
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = url);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _show(String url, OpdsPage page, double offset) {
    setState(() {
      _page = page;
      _current = url;
      _address.text = url;
      _failed = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _page != page) return;
      _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  Future<void> _select(OpdsEntry entry) async {
    if (_busy) return;
    if (entry.format == 'browse') {
      await _open(entry.url);
      return;
    }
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
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.download),
            ),
          ],
        );
      },
    );
    if (!mounted || approved != true || _busy) return;
    setState(() => _importing = true);
    try {
      final book = await widget.catalog.importOpds(entry);
      if (mounted) Navigator.of(context).pop(book);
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
      canPop: !_importing && (_loading || _history.isEmpty),
      onPopInvokedWithResult: (popped, _) {
        if (popped || _busy || _history.isEmpty) return;
        final previous = _history.removeLast();
        _show(previous.url, previous.page, previous.offset);
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !_importing,
          title: Text(
            page != null && page.title.isNotEmpty ? page.title : s.opdsCatalog,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_busy) const LoadingBar(),
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount:
                      1 + (page?.entries.length ?? 0) + (next == null ? 0 : 1),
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
                              Text(s.opdsEmpty),
                          ],
                        ),
                      );
                    }
                    if (index > page!.entries.length) {
                      return TextButton(
                        onPressed: _busy ? null : () => _open(next!),
                        child: Text(s.nextPage),
                      );
                    }
                    final entry = page.entries[index - 1];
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
