part of 'opds_catalog.dart';

/// This dialog has access only to local address storage. It returns an
/// address to the editor, never a request to open or import anything.
class _SavedCatalogs extends StatefulWidget {
  const _SavedCatalogs({
    required this.store,
    required this.loaded,
    required this.current,
    required this.onUnsupported,
    required this.onSaveRequested,
  });

  final SavedOpdsCatalogs store;
  final String? loaded;
  final bool Function() current;
  final VoidCallback onUnsupported, onSaveRequested;

  @override
  State<_SavedCatalogs> createState() => _SavedCatalogsState();
}

class _SavedCatalogsState extends State<_SavedCatalogs> {
  static const _limit = 24;
  OpdsSaved? _saved;
  OpdsSaveIssue? _issue;
  bool _busy = false;
  bool _writing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  bool get _current => mounted && widget.current();

  Future<void> _read({bool stale = false}) async {
    if (!_current || _busy) return;
    setState(() {
      _busy = true;
      _saved = null;
      _issue = null;
    });
    try {
      final saved = await widget.store.savedCatalogs();
      if (!_current) return;
      if (saved == null) throw OpdsSaveIssue.unsupported;
      _saved = saved;
      if (stale) _issue = OpdsSaveIssue.stale;
    } catch (error) {
      if (_current) _failure(error);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  void _failure(Object error) {
    _issue = error is OpdsSaveIssue ? error : OpdsSaveIssue.storage;
    if (_issue == OpdsSaveIssue.unsupported) widget.onUnsupported();
    if (_issue == OpdsSaveIssue.unsupported ||
        _issue == OpdsSaveIssue.storage) {
      _saved = null;
    }
  }

  bool _canUse(OpdsSaved shown) =>
      _current &&
      !_busy &&
      identical(shown, _saved) &&
      ModalRoute.of(context)?.isCurrent == true &&
      SecurityScope.maybeOf(context)?.busy != true;

  Future<void> _change(
    OpdsSaved shown,
    String url, {
    required bool remove,
  }) async {
    if (!_canUse(shown) ||
        shown.urls.contains(url) != remove ||
        !remove && (url != widget.loaded || shown.urls.length >= _limit)) {
      return;
    }
    // The local write may commit even if the session closes before it replies.
    if (!remove) widget.onSaveRequested();
    setState(() {
      _busy = _writing = true;
      _issue = null;
    });
    var stale = false;
    try {
      final saved = await widget.store.changeSavedCatalog(
        url,
        remove: remove,
        revision: shown.revision,
      );
      if (!_current) return;
      _saved = saved;
    } catch (error) {
      if (!_current) return;
      stale = error == OpdsSaveIssue.stale;
      if (!stale) _failure(error);
    } finally {
      if (_current) setState(() => _busy = _writing = false);
    }
    // A changed revision authorizes only a new review, never a repeated write.
    if (stale) await _read(stale: true);
  }

  @override
  Widget build(BuildContext context) {
    final security = SecurityScope.maybeOf(context);
    if (ReadingScope.maybeOf(context)?.incognito != false ||
        security?.sealed == true ||
        !_current) {
      return const SizedBox.shrink();
    }
    final s = context.l10n;
    final saved = _saved;
    final loaded = widget.loaded;
    final blocked = _busy || security?.busy == true;
    final message = switch (_issue) {
      OpdsSaveIssue.invalid => s.bookFlowOpdsInvalid,
      OpdsSaveIssue.limit => s.bookFlowOpdsLimit,
      OpdsSaveIssue.stale => s.bookFlowOpdsChanged,
      OpdsSaveIssue.unsupported => s.bookFlowOpdsUnsupported,
      OpdsSaveIssue.storage => s.bookFlowOpdsStorage,
      null => null,
    };
    return PopScope<String>(
      canPop: !_writing,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(Space.lg),
        title: Text(s.bookFlowOpdsSaved),
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_busy) const LoadingBar(),
              if (message != null)
                Semantics(liveRegion: true, child: Text(message)),
              if (saved != null) ...[
                Text(s.bookFlowOpdsRememberHint),
                if (loaded != null && !saved.urls.contains(loaded)) ...[
                  const SizedBox(height: Space.sm),
                  if (saved.urls.length >= _limit)
                    Text(s.bookFlowOpdsLimit)
                  else
                    FilledButton.tonalIcon(
                      onPressed: blocked
                          ? null
                          : () => _change(saved, loaded, remove: false),
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: Text(s.bookFlowOpdsRemember),
                    ),
                ],
                const SizedBox(height: Space.md),
                Text(
                  saved.urls.isEmpty ? s.bookFlowOpdsNone : s.bookFlowOpdsFill,
                ),
                for (final url in saved.urls)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(url, textDirection: TextDirection.ltr),
                    onTap: blocked
                        ? null
                        : () {
                            if (_canUse(saved)) Navigator.pop(context, url);
                          },
                    trailing: IconButton(
                      tooltip: s.remove,
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: blocked
                          ? null
                          : () => _change(saved, url, remove: true),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          if (saved == null &&
              message != null &&
              _issue != OpdsSaveIssue.unsupported)
            TextButton(
              onPressed: blocked ? null : () => _read(),
              child: Text(s.retry),
            ),
          TextButton(
            onPressed: _writing ? null : () => Navigator.pop(context),
            child: Text(s.close),
          ),
        ],
      ),
    );
  }
}
