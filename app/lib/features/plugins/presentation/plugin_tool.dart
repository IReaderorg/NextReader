part of 'plugins_page.dart';

typedef _ReaderImage = ({
  int page,
  int count,
  int size,
  Future<Uint8List> Function() read,
  bool Function() current,
});

/// Offer only installed tools that understand the host's image contract.
/// A page is read locally after selection. Running a tool is a separate action.
Future<void> Function(int)? readerImageTool(
  BuildContext context, {
  required int count,
  required int Function(int) size,
  required Future<Uint8List> Function(int) read,
  required bool Function() current,
}) {
  bool accepts(String? kind) => kind == 'ocr' || kind == 'imageTranslation';
  final controller = _readerTools(context, accepts);
  if (controller == null || count < 1) return null;
  return (page) async {
    if (page < 0 || page >= count || !context.mounted || !current()) return;
    await _chooseReaderTool(
      context,
      controller,
      accepts,
      current,
      image: (
        page: page,
        count: count,
        size: size(page),
        read: () => read(page),
        current: current,
      ),
    );
  };
}

bool _acceptsText(String? kind) =>
    kind == 'dictionary' || kind == 'textProcessing' || kind == 'ai';

/// The passage is an editable local draft. Only Run can invoke a tool.
Future<void> Function(String)? readerTextTool(
  BuildContext context, {
  required bool Function() current,
}) {
  final controller = _readerTools(context, _acceptsText);
  if (controller == null) return null;
  return (text) async {
    if (text.isEmpty || text.length > 8192) return;
    await _chooseReaderTool(
      context,
      controller,
      _acceptsText,
      current,
      passage: (text: text, current: current),
    );
  };
}

PluginController? _readerTools(
  BuildContext context,
  bool Function(String?) accepts,
) {
  final scope = PluginScope.maybeOf(context);
  final controller = scope?.controller;
  if (controller?.store is! PluginToolStore ||
      !scope!.enabled.any((item) => accepts(item.toolKind))) {
    return null;
  }
  return controller;
}

typedef _ReaderPassage = ({String text, bool Function() current});

Future<void> _chooseReaderTool(
  BuildContext context,
  PluginController controller,
  bool Function(String?) accepts,
  bool Function() current, {
  _ReaderImage? image,
  _ReaderPassage? passage,
}) async {
  bool active() =>
      context.mounted &&
      current() &&
      ModalRoute.of(context)?.isCurrent == true &&
      identical(PluginScope.maybeOf(context)?.controller, controller);
  if (!active()) return;
  final store = controller.store;
  final library = controller.library;
  if (store is! PluginToolStore || library == null) return;
  final tools = library.installed
      .where(
        (item) =>
            item.enabled &&
            item.info.kind == PluginKind.tool &&
            accepts(item.info.toolKind),
      )
      .toList(growable: false);
  if (tools.isEmpty) return;
  final choice = tools.length == 1
      ? tools.single
      : await sheet<PluginPackage>(
          context,
          ListView.builder(
            shrinkWrap: true,
            itemCount: tools.length + 1,
            itemBuilder: (context, index) {
              final s = context.l10n;
              if (index == 0) {
                return ListTile(
                  title: Text(
                    image == null
                        ? s.pluginTool
                        : s.imageReaderPage(image.page + 1, image.count),
                  ),
                  subtitle: Text(s.pluginToolHint),
                  trailing: const CloseButton(),
                );
              }
              final plugin = tools[index - 1];
              return ListTile(
                title: Text(plugin.info.name),
                subtitle: Text(plugin.info.type(s)),
                onTap: () => Navigator.pop(context, plugin),
              );
            },
          ),
        );
  if (choice == null || !context.mounted || !active()) return;
  if (controller.library?.revision != library.revision) {
    notify(context, context.l10n.pluginStale);
    return;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _ToolPage(
        controller: controller,
        store: store,
        plugin: choice,
        revision: library.revision,
        image: image,
        passage: passage,
      ),
    ),
  );
}

class _ToolPage extends StatefulWidget {
  const _ToolPage({
    required this.controller,
    required this.store,
    required this.plugin,
    required this.revision,
    this.image,
    this.passage,
  }) : assert(image == null || passage == null);

  final PluginController controller;
  final PluginToolStore store;
  final PluginPackage plugin;
  final int revision;
  final _ReaderImage? image;
  final _ReaderPassage? passage;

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
  ResizeImage? _preview;
  PluginToolResult? _result;
  PluginIssue? _error;
  bool _busy = false;
  bool _seeded = false;
  int _generation = 0;

  bool get _blocked =>
      _security?.sealed != false ||
      _reading?.incognito != false ||
      widget.image?.current() == false ||
      widget.passage?.current() == false;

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
          ?.downloads
          .registry;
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
    final generation = _generation;
    final info = await widget.store.toolInfo(
      widget.plugin.info,
      widget.revision,
    );
    if (widget.passage case final passage?) {
      if (!_acceptsText(info.kind) ||
          widget.plugin.info.toolKind != info.kind ||
          info.imageInput ||
          info.fileInput ||
          (info.kind == 'ai') != (info.origin != null)) {
        throw const PluginFailure(PluginIssue.mismatch);
      }
      if (!mounted || generation != _generation || _blocked || !_installed) {
        throw const PluginFailure(PluginIssue.stale);
      }
      if (!_seeded) {
        _seeded = true;
        _text.text = passage.text;
      }
    }
    if (widget.image case final image?) {
      if (!info.imageInput ||
          info.origin == null ||
          (info.kind != 'ocr' && info.kind != 'imageTranslation')) {
        throw const PluginFailure(PluginIssue.mismatch);
      }
      if (image.size < 1 || image.size > info.limit) {
        throw const PluginFailure(PluginIssue.inputLimit);
      }
      bool current() =>
          mounted &&
          generation == _generation &&
          !_blocked &&
          _installed &&
          ModalRoute.of(context)?.isCurrent == true;
      if (!current()) throw const PluginFailure(PluginIssue.stale);
      final bytes = await image.read();
      if (!current() || bytes.length != image.size) {
        throw const PluginFailure(PluginIssue.stale);
      }
      _bytes = bytes;
      _preview = ResizeImage(
        MemoryImage(bytes),
        width: 384,
        height: 384,
        policy: ResizeImagePolicy.fit,
      );
    }
    if (mounted && !_blocked && info.kind == 'source') await _sources?.load();
    return info;
  }

  void _guard() {
    if (!mounted || (!_blocked && _installed)) return;
    final review = _review;
    _review = null;
    if (review != null && review.isActive) {
      review.navigator?.removeRoute(review);
    }
    setState(_clear);
  }

  void _forgetImage() {
    final preview = _preview;
    _preview = null;
    if (preview != null) unawaited(preview.evict());
  }

  void _clear() {
    _generation++;
    _forgetImage();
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
    _forgetImage();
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
          if (widget.image case final image?)
            s.imageReaderPage(image.page + 1, image.count),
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
        if (saved && current() && mounted) {
          notify(context, context.l10n.pluginSaved);
        }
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
                        onPressed: () => setState(() {
                          _info = _load();
                        }),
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
            Text(
              widget.plugin.info.type(s),
              style: theme.textTheme.titleMedium,
            ),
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
            if (widget.image case final image?) ...[
              const SizedBox(height: Space.md),
              Text(
                s.imageReaderPage(image.page + 1, image.count),
                style: theme.textTheme.titleMedium,
              ),
              Text(s.pluginPageScope),
              if (_preview case final preview?) ...[
                const SizedBox(height: Space.sm),
                Image(
                  image: preview,
                  height: 168,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (context, _, _) => Text(s.pluginToolFailed),
                ),
              ],
            ] else if (file) ...[
              const SizedBox(height: Space.md),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _pick(info),
                icon: Icon(
                  info.imageInput ? Icons.image_outlined : Icons.attach_file,
                ),
                label: Text(
                  info.imageInput ? s.pluginPickImage : s.pluginPickFile,
                ),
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
                  onPressed: _busy || !ready || tooLarge
                      ? null
                      : () => _run(info),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(s.pluginRun),
                );
              },
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final issue?) ...[
              const SizedBox(height: Space.md),
              Text(
                issue.message(s),
                style: TextStyle(color: theme.colorScheme.error),
              ),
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
                          : () => _perform(
                              info,
                              (_) => openSource(context, info.sourceId!),
                            ),
                      icon: const Icon(Icons.open_in_new),
                      label: Text(s.pluginOpenSource),
                    ),
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => copyText(context, result.text),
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
                    onPressed: _busy
                        ? null
                        : widget.image == null
                        ? () => setState(_clear)
                        : () {
                            setState(_clear);
                            Navigator.pop(context);
                          },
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
