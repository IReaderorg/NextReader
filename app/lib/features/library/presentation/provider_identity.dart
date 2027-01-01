part of 'provider_links_page.dart';

/// Optional offline hints. Typing, switching a provider or losing the active
/// installation immediately invalidates the old suggestions.
class _ProviderHints extends StatefulWidget {
  const _ProviderHints({
    required this.repository,
    required this.registry,
    required this.sourceId,
    required this.url,
    required this.builder,
  });

  final ProviderIdentityRepository repository;
  final SourceRegistry registry;
  final String? sourceId;
  final TextEditingController url;
  final Widget Function(BuildContext, ProviderIdentity) builder;

  @override
  State<_ProviderHints> createState() => _ProviderHintsState();
}

class _ProviderHintsState extends State<_ProviderHints> {
  StreamSubscription<void>? _changes;
  Timer? _timer;
  ProviderIdentity? _details;
  int _revision = 0;
  String? _lastUrl;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(_ProviderHints oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.registry != oldWidget.registry ||
        widget.sourceId != oldWidget.sourceId ||
        widget.url != oldWidget.url ||
        widget.repository != oldWidget.repository) {
      oldWidget.url.removeListener(_changed);
      _subscribe();
    }
  }

  void _subscribe() {
    _changes?.cancel();
    _changes = widget.registry.changes.listen((_) {
      if (mounted) setState(_load);
    });
    widget.url.addListener(_changed);
    _load();
  }

  void _changed() {
    if (mounted && widget.url.text.trim() != _lastUrl) setState(_load);
  }

  void _load() {
    _timer?.cancel();
    _details = null;
    final revision = ++_revision;
    final raw = widget.url.text.trim();
    _lastUrl = raw;
    final entry = widget.registry.find(widget.sourceId ?? '');
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.sha256.isEmpty ||
        raw.isEmpty ||
        raw.length > 4096) {
      return;
    }
    final Uri url;
    try {
      url = sourceUrl(raw, origin: entry.source.base);
    } on FormatException {
      return;
    }
    if (url.hasQuery ||
        url.hasFragment ||
        url.toString() != raw ||
        (url.scheme != 'https' && url.scheme != 'http')) {
      return;
    }
    _timer = Timer(const Duration(milliseconds: 450), () async {
      try {
        final details = await widget.repository.sourceIdentity(
          entry.source,
          url,
        );
        if (!mounted ||
            revision != _revision ||
            details == null ||
            !identical(entry, widget.registry.find(entry.source.id))) {
          return;
        }
        setState(() => _details = details);
      } on SourceFailure {
        // Optional source data never blocks a manual, offline edit.
      }
    });
  }

  @override
  void dispose() {
    widget.url.removeListener(_changed);
    _changes?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final details = _details;
    if (details == null ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true) {
      return const SizedBox.shrink();
    }
    return widget.builder(context, details);
  }
}

class _HintChoice extends StatelessWidget {
  const _HintChoice({
    required this.label,
    required this.value,
    required this.apply,
  });
  final String label;
  final String value;
  final VoidCallback apply;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(value),
    subtitle: Text(label),
    trailing: const Icon(Icons.add_rounded),
    onTap: apply,
  );
}
