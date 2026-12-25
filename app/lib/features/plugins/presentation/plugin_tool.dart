part of 'plugins_page.dart';

class _ToolPage extends StatefulWidget {
  const _ToolPage({
    required this.controller,
    required this.store,
    required this.plugin,
    required this.revision,
  });

  final PluginController controller;
  final PluginToolStore store;
  final PluginPackage plugin;
  final int revision;

  @override
  State<_ToolPage> createState() => _ToolPageState();
}

class _ToolPageState extends State<_ToolPage> {
  final _text = TextEditingController();
  SecurityController? _security;
  ReadingPreferences? _reading;
  SourceRegistry? _sources;
  StreamSubscription<void>? _changes;
  Future<PluginToolInfo>? _info;
  ModalRoute<dynamic>? _review;
  Uint8List? _bytes;
  PluginToolResult? _result;
  PluginIssue? _error;
  bool _busy = false;
  int _generation = 0;

  bool get _blocked =>
      _security?.sealed != false || _reading?.incognito != false;

  bool get _installed {
    final library = widget.controller.library;
    return library != null &&
        library.revision == widget.revision &&
        library.installed.any(
          (item) =>
              item.enabled &&
              item.info.id == widget.plugin.info.id &&
              item.info.sha256 == widget.plugin.info.sha256,
        );
  }

  bool _available(PluginToolInfo info) {
    if (info.kind != 'source') return true;
    final id = info.sourceId;
    final installed = id == null ? null : _sources?.find(id);
    return installed != null && installed.enabled && !installed.source.adult;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_guard);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (_security != security || _reading != reading) {
      _security?.removeListener(_guard);
      _reading?.removeListener(_guard);
      _security = security?..addListener(_guard);
      _reading = reading?..addListener(_guard);
      _clear();
    }
    if (widget.plugin.info.toolKind == 'source') {
      final sources = context
          .dependOnInheritedWidgetOfExactType<DownloadScope>()
          ?.downloads.registry;
      if (sources != _sources) {
        _changes?.cancel();
        _sources = sources;
        _changes = sources?.changes.listen((_) {
          if (mounted) setState(_clear);
        });
        _info = null;
        _clear();
      }
    }
    if (!_blocked && _installed) _info ??= _load();
  }

  Future<PluginToolInfo> _load() async {
    final info = await widget.store.toolInfo(widget.plugin.info, widget.revision);
    if (mounted && !_blocked && info.kind == 'source') await _sources?.load();
    return info;
  }

  void _guard() {
    if (!mounted || (!_blocked && _installed)) return;
    final review = _review;
    _review = null;
    if (review != null && review.isActive) review.navigator?.removeRoute(review);
    setState(_clear);
  }

  void _clear() {
    _generation++;
    _busy = false;
    _text.clear();
    _bytes = null;
    _result = null;
    _error = null;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_guard);
    _security?.removeListener(_guard);
    _reading?.removeListener(_guard);
    _changes?.cancel();
    _text.dispose();
    _bytes = null;
    _result = null;
    super.dispose();
  }

  Future<void> _perform(
    PluginToolInfo info,
    Future<void> Function(bool Function() current) work,
  ) async {
    if (_busy) return;
    final generation = _generation;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        generation == _generation &&
        route?.isCurrent == true &&
        !_blocked &&
        _installed &&
        _available(info);
    if (!current()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work(current);
    } on PluginFailure catch (failure) {
      if (current()) {
        _error = failure.issue;
        if (_error == PluginIssue.stale) await widget.controller.restore();
      }
    } catch (_) {
      if (current()) _error = PluginIssue.toolFailed;
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _pick(PluginToolInfo info) => _perform(info, (current) async {
    final bytes = await widget.store.pickInput(info);
    if (!current() || bytes == null) return;
    _result = null;
    _bytes = bytes;
  });

  Future<void> _run(PluginToolInfo info) => _perform(info, (current) async {
    final s = context.l10n;
    final bytes = _bytes ?? Uint8List(0);
    final text = _text.text;
    if (info.origin case final origin?) {
      final approved = await confirmReaderAction(
        context,
        s.pluginRun,
        [
          widget.plugin.info.name,
          origin,
          if (bytes.isNotEmpty) s.pluginSize(bytes.length.toString()),
          s.pluginRunConsent,
        ].join('\n\n'),
        action: s.approve,
        onRoute: (route) => _review = route,
      );
      _review = null;
      if (!approved || !current()) return;
    }
    setState(() => _result = null);
    final result = await widget.store.runTool(
      info,
      text: text,
      bytes: bytes,
      approvedOrigin: info.origin,
      consent: true,
      approved: current,
    );
    if (current()) _result = result;
  });

  Future<void> _save(PluginToolInfo info, PluginToolResult result) =>
      _perform(info, (current) async {
        final saved = await widget.store.saveResult(result, approved: current);
        if (saved && current() && mounted) notify(context, context.l10n.pluginSaved);
      });

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(widget.plugin.info.name)),
      body: SafeArea(
        child: _blocked || !_installed
            ? EmptyPanel(
                title: s.pluginTool,
                message: _blocked ? s.pluginPrivacy : s.pluginStale,
              )
            : FutureBuilder<PluginToolInfo>(
                future: _info,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final info = snapshot.data;
                  if (info == null || !_available(info)) {
                    final failure = snapshot.error;
                    return EmptyPanel(
                      title: s.pluginTool,
                      message: info != null
                          ? s.downloadUnavailable
                          : failure is PluginFailure
                          ? failure.issue.message(s)
                          : s.pluginToolFailed,
                      action: TextButton(
                        onPressed: () => setState(() => _info = _load()),
                        child: Text(s.retry),
                      ),
                    );
                  }
                  return _body(info, s);
                },
              ),
      ),
    );
  }

  Widget _body(PluginToolInfo info, AppStrings s) {
    final theme = Theme.of(context);
    final file = info.imageInput || info.fileInput;
    final prompt = info.kind == 'imageTranslation';
    final source = info.kind == 'source';
    final openSource = PluginScope.maybeOf(context)?.openSource;
    final bytes = _bytes;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Space.rail),
        child: ListView(
          padding: const EdgeInsets.all(Space.page),
          children: [
            Text(widget.plugin.info.type(s), style: theme.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            if (info.origin case final origin?) ...[
              Text(s.pluginWebsite, style: theme.textTheme.labelLarge),
              Text(origin, textDirection: TextDirection.ltr),
            ] else
              Text(s.pluginLocalRun),
            if (!source) ...[
              const SizedBox(height: Space.lg),
              Text(s.pluginInputLimit, style: theme.textTheme.labelLarge),
              Text(s.pluginSize(info.limit.toString())),
            ],
            if (file) ...[
              const SizedBox(height: Space.md),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _pick(info),
                icon: Icon(info.imageInput ? Icons.image_outlined : Icons.attach_file),
                label: Text(info.imageInput ? s.pluginPickImage : s.pluginPickFile),
              ),
              if (bytes != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.pluginSelected),
                  subtitle: Text(s.pluginSize(bytes.length.toString())),
                  trailing: IconButton(
                    tooltip: s.remove,
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _bytes = null;
                            _result = null;
                            _error = null;
                          }),
                    icon: const Icon(Icons.close),
                  ),
                ),
            ],
            if ((!file && !source) || prompt) ...[
              const SizedBox(height: Space.lg),
              TextField(
                controller: _text,
                enabled: !_busy,
                minLines: prompt ? 2 : 4,
                maxLines: 10,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                maxLength: prompt ? 512 : info.limit,
                maxLengthEnforcement: MaxLengthEnforcement.none,
                decoration: InputDecoration(
                  labelText: prompt ? s.pluginPrompt : s.pluginInput,
                  alignLabelWithHint: true,
                ),
                onChanged: (_) {
                  if (_result == null && _error == null) return;
                  setState(() {
                    _result = null;
                    _error = null;
                  });
                },
              ),
            ],
            const SizedBox(height: Space.lg),
            ValueListenableBuilder(
              valueListenable: _text,
              builder: (context, value, _) {
                final ready = file
                    ? bytes != null && bytes.isNotEmpty
                    : source || value.text.isNotEmpty;
                final tooLarge = prompt
                    ? value.text.runes.length > 512
                    : value.text.length > info.limit;
                return FilledButton.icon(
                  onPressed: _busy || !ready || tooLarge ? null : () => _run(info),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(s.pluginRun),
                );
              },
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final issue?) ...[
              const SizedBox(height: Space.md),
              Text(issue.message(s), style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (_result case final result?) ...[
              const SizedBox(height: Space.xl),
              Text(s.pluginOutput, style: theme.textTheme.titleMedium),
              const SizedBox(height: Space.sm),
              SelectableText(result.text, maxLines: 12),
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  if (source && openSource != null)
                    FilledButton.tonalIcon(
                      onPressed: _busy
                          ? null
                          : () => _perform(info, (_) => openSource(context, info.sourceId!)),
                      icon: const Icon(Icons.open_in_new),
                      label: Text(s.pluginOpenSource),
                    ),
                  TextButton.icon(
                    onPressed: _busy ? null : () => copyText(context, result.text),
                    icon: const Icon(Icons.copy),
                    label: Text(s.copy),
                  ),
                  if (result.filename != null)
                    TextButton.icon(
                      onPressed: _busy ? null : () => _save(info, result),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(s.pluginSave),
                    ),
                  TextButton.icon(
                    onPressed: _busy ? null : () => setState(_clear),
                    icon: const Icon(Icons.clear_all),
                    label: Text(s.clear),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
