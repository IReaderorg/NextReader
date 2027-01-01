part of 'editors.dart';

class _ModelPicker extends StatefulWidget {
  const _ModelPicker({
    super.key,
    required this.catalog,
    required this.provider,
    required this.address,
    required this.model,
    this.apiKey,
  });

  final TranslationModelCatalog catalog;
  final TranslationProviderKind provider;
  final TextEditingController address;
  final TextEditingController model;
  final TextEditingController? apiKey;

  @override
  State<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<_ModelPicker>
    with WidgetsBindingObserver {
  List<TranslationModel> models = const [];
  int revision = 0;
  bool loading = false;
  bool _testing = false;
  TranslationConnectionCheck? _testResult;
  bool _dialogOpen = false;
  ModalRoute<dynamic>? _dialog;
  Object? _session;
  bool _previous = false;
  bool _empty = false;
  late String endpoint;
  late String _lastKey;

  bool get _busy => loading || _testing;

  bool get requiresKey => switch (widget.provider) {
    TranslationProviderKind.gemini ||
    TranslationProviderKind.openAi ||
    TranslationProviderKind.deepSeek ||
    TranslationProviderKind.claude => true,
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    endpoint = widget.address.text;
    _lastKey = widget.apiKey?.text ?? '';
    widget.address.addListener(_addressChanged);
    widget.apiKey?.addListener(_apiKeyChanged);
  }

  void _addressChanged() {
    if (endpoint == widget.address.text) return;
    setState(_invalidate);
  }

  void _apiKeyChanged() {
    final next = widget.apiKey?.text ?? '';
    if (_lastKey == next) return;
    _lastKey = next;
    if (_testResult != null) setState(() => _testResult = null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = (
      security,
      security?.coverSession,
      security?.sealed,
      reading,
      reading?.incognito,
    );
    if (_session != null && _session != session) _invalidate();
    _session = session;
  }

  void _dismissDialog() {
    final route = _dialog;
    _dialog = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  // The dialog lives above the editor. Retire only that route if the
  // provider, endpoint, profile or privacy session changes underneath it.
  Future<String?> _show(int request, Widget child) async {
    _dialogOpen = true;
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialog) {
          _dialog = ModalRoute.of(dialog);
          if (!mounted || request != revision) {
            _dismissDialog();
            return const SizedBox.shrink();
          }
          return child;
        },
      );
    } finally {
      _dialog = null;
      _dialogOpen = false;
    }
  }

  void _invalidate() {
    revision++;
    _dismissDialog();
    endpoint = widget.address.text;
    _lastKey = widget.apiKey?.text ?? '';
    models = const [];
    loading = false;
    _testing = false;
    _testResult = null;
    _previous = false;
    _empty = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted && _busy) {
      setState(() {
        revision++;
        loading = false;
        _testing = false;
      });
    }
  }

  @override
  void didUpdateWidget(_ModelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.address != oldWidget.address) {
      oldWidget.address.removeListener(_addressChanged);
      widget.address.addListener(_addressChanged);
    }
    if (widget.apiKey != oldWidget.apiKey) {
      oldWidget.apiKey?.removeListener(_apiKeyChanged);
      widget.apiKey?.addListener(_apiKeyChanged);
    }
    if (endpoint != widget.address.text ||
        widget.model != oldWidget.model ||
        widget.address != oldWidget.address ||
        widget.provider != oldWidget.provider ||
        !identical(widget.catalog, oldWidget.catalog)) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _dismissDialog();
    WidgetsBinding.instance.removeObserver(this);
    widget.address.removeListener(_addressChanged);
    widget.apiKey?.removeListener(_apiKeyChanged);
    super.dispose();
  }

  Uri? _validatedDestination() {
    final destination = endpoint.trim();
    final uri = Uri.tryParse(destination);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      notify(context, context.l10n.modelsAddress);
      return null;
    }
    return uri;
  }

  Future<void> _refresh() async {
    if (_busy || _dialogOpen || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final destination = endpoint.trim();
    final uri = _validatedDestination();
    if (uri == null) return;
    final request = ++revision;
    final catalog = widget.catalog;
    final provider = widget.provider;
    bool current() =>
        mounted &&
        request == revision &&
        identical(catalog, widget.catalog) &&
        ModalRoute.of(context)?.isCurrent == true;
    final key = await _show(
      request,
      _ModelConsent(
        destination: uri.origin,
        provider: provider,
        requiresKey: requiresKey,
        initialKey: widget.apiKey?.text.trim() ?? '',
      ),
    );
    if (key == null || !current()) return;
    setState(() => loading = true);
    var shouldOpenPicker = false;
    try {
      final result = await catalog.models(
        provider: provider,
        endpoint: destination,
        apiKey: key,
      );
      if (!mounted || !current()) return;
      shouldOpenPicker = result.isNotEmpty;
      setState(() {
        models = result;
        _previous = false;
        _empty = result.isEmpty;
        loading = false;
      });
    } catch (error) {
      if (!mounted || !current()) return;
      setState(() {
        _empty = false;
        _previous = models.isNotEmpty;
      });
      notify(
        context,
        error is TranslationFailure
            ? translationIssueMessage(context.l10n, error.issue)
            : context.l10n.modelsFailed,
      );
    } finally {
      if (mounted && revision == request && loading) {
        setState(() => loading = false);
      }
    }
    if (shouldOpenPicker && mounted && current()) {
      await _choose();
    }
  }

  Future<void> _testConnection() async {
    final Object catalog = widget.catalog;
    if (catalog is! TranslationConnectionTester ||
        _busy ||
        _dialogOpen ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final tester = catalog;
    final destination = endpoint.trim();
    final uri = _validatedDestination();
    if (uri == null) return;
    final request = ++revision;
    final provider = widget.provider;
    bool current() =>
        mounted &&
        request == revision &&
        identical(catalog, widget.catalog) &&
        ModalRoute.of(context)?.isCurrent == true;
    final key = await _show(
      request,
      _ModelConsent(
        destination: uri.origin,
        provider: provider,
        requiresKey: requiresKey,
        initialKey: widget.apiKey?.text.trim() ?? '',
        isTest: true,
      ),
    );
    if (key == null || !current()) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final selectedModel = widget.model.text.trim();
      final status = await tester.testConnection(
        provider: provider,
        endpoint: destination,
        apiKey: key,
        model: selectedModel.isEmpty ? null : selectedModel,
      );
      if (!mounted || !current()) return;
      setState(() => _testResult = status);
    } catch (error) {
      if (!mounted || !current()) return;
      final issue = error is TranslationFailure
          ? error.issue
          : TranslationIssue.unavailable;
      setState(
        () => _testResult = TranslationConnectionCheck(ok: false, issue: issue),
      );
    } finally {
      if (mounted && revision == request) setState(() => _testing = false);
    }
  }

  String _connectionMessage(AppStrings s, TranslationConnectionCheck check) {
    if (check.ok) {
      return s.modelsTestOk(check.statusCode ?? 200, check.latencyMs);
    }
    final code = check.statusCode;
    if (code == 401 || code == 403) return s.modelsTestAuth(code!);
    if (code == 404) return s.modelsTestNotFound;
    if (code == 429) return s.modelsTestRateLimit;
    if (code == 400 || code == 422) return s.modelsTestRejected(code!);
    if (code != null) return s.modelsTestHttpError(code);
    return switch (check.issue) {
      TranslationIssue.timeout => s.modelsTestTimeout,
      TranslationIssue.credentials => s.savedTranslationCredentials,
      TranslationIssue.rejected => s.modelsAddress,
      _ => s.modelsTestFailed,
    };
  }

  Future<void> _choose() async {
    if (_busy ||
        _dialogOpen ||
        models.isEmpty ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final request = revision;
    final current = widget.model.text;
    final choices = models;
    final provider = widget.provider;
    final previous = _previous;
    final id = await _show(
      request,
      _ModelSearch(
        models: choices,
        current: current,
        provider: provider,
        previous: previous,
      ),
    );
    if (!mounted ||
        id == null ||
        revision != request ||
        !identical(models, choices) ||
        widget.model.text != current ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (id != current) {
      widget.model.value = TextEditingValue(
        text: id,
        selection: TextSelection.collapsed(offset: id.length),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (kIsWeb && requiresKey) return Text(s.modelsNative);
    final scheme = Theme.of(context).colorScheme;
    final status = _testResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            if (!_busy && (_previous || _empty))
              Semantics(
                liveRegion: true,
                child: Text(
                  _previous ? s.libraryCarePreviousModels : s.noResultsFound,
                ),
              ),
            OutlinedButton.icon(
              key: const Key('models-refresh'),
              onPressed: _busy ? null : _refresh,
              icon: loading
                  ? const SizedBox.square(
                      dimension: 18,
                      child: LoadingSpinner(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(s.modelsRefresh),
            ),
            if (widget.catalog is TranslationConnectionTester)
              OutlinedButton.icon(
                key: const Key('models-test'),
                onPressed: _busy ? null : _testConnection,
                icon: _testing
                    ? const SizedBox.square(
                        dimension: 18,
                        child: LoadingSpinner(strokeWidth: 2),
                      )
                    : const Icon(Icons.network_check_rounded),
                label: Text(s.modelsTestConnection),
              ),
            if (models.isNotEmpty)
              FilledButton.tonalIcon(
                key: const Key('models-search'),
                onPressed: _busy ? null : _choose,
                icon: const Icon(Icons.search),
                label: Text(s.modelsSearch),
              ),
          ],
        ),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: Semantics(
              liveRegion: true,
              child: Row(
                key: const Key('models-test-status'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    status.ok
                        ? Icons.check_circle_outline_rounded
                        : Icons.error_outline_rounded,
                    size: 18,
                    color: status.ok ? scheme.primary : scheme.error,
                  ),
                  const SizedBox(width: Space.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _connectionMessage(s, status),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: status.ok
                                    ? scheme.primary
                                    : scheme.error,
                              ),
                        ),
                        if (status.detail case final detail?
                            when detail.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: Space.xs / 2),
                            child: Text(
                              detail.trim(),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: status.ok
                                        ? scheme.onSurfaceVariant
                                        : scheme.error,
                                  ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _ModelConsent extends StatefulWidget {
  const _ModelConsent({
    required this.destination,
    required this.provider,
    required this.requiresKey,
    this.initialKey = '',
    this.isTest = false,
  });
  final String destination;
  final TranslationProviderKind provider;
  final bool requiresKey;
  final String initialKey;
  final bool isTest;

  @override
  State<_ModelConsent> createState() => _ModelConsentState();
}

class _ModelConsentState extends State<_ModelConsent>
    with WidgetsBindingObserver {
  late final secret = TextEditingController(text: widget.initialKey);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted) {
      secret.clear();
      if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final acceptsKey =
        !kIsWeb &&
        (widget.requiresKey ||
            widget.provider == TranslationProviderKind.openAiCompatible ||
            widget.provider == TranslationProviderKind.openRouter ||
            widget.provider == TranslationProviderKind.nvidia);
    return AlertDialog(
      scrollable: true,
      title: Text(widget.isTest ? s.modelsTestConnection : s.modelsRefresh),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.provider.localizedLabel(s)),
          Text(widget.destination, textDirection: TextDirection.ltr),
          const SizedBox(height: Space.md),
          Text(
            widget.isTest
                ? (acceptsKey ? s.modelsTestPrivate : s.modelsTestPublic)
                : (acceptsKey ? s.modelsPrivate : s.modelsPublic),
          ),
          if (widget.provider.showLocalNetworkWarning(widget.destination))
            Text(s.tuningOllamaHttp),
          if (acceptsKey)
            TextField(
              key: const Key('models-api-key'),
              controller: secret,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autofillHints: null,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: widget.requiresKey
                    ? s.modelsKey
                    : s.translationApiKey,
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: secret,
          builder: (context, value, _) => FilledButton(
            key: const Key('models-confirm'),
            onPressed: widget.requiresKey && value.text.trim().isEmpty
                ? null
                : () {
                    if (ModalRoute.isCurrentOf(context) != true) return;
                    final key = acceptsKey ? secret.text.trim() : '';
                    if (widget.requiresKey && key.isEmpty) return;
                    secret.clear();
                    Navigator.pop(context, key);
                  },
            child: Text(widget.isTest ? s.modelsTest : s.refresh),
          ),
        ),
      ],
    );
  }
}

class _ModelSearch extends StatefulWidget {
  const _ModelSearch({
    required this.models,
    required this.current,
    required this.provider,
    required this.previous,
  });
  final List<TranslationModel> models;
  final String current;
  final TranslationProviderKind provider;
  final bool previous;

  @override
  State<_ModelSearch> createState() => _ModelSearchState();
}

class _ModelSearchState extends State<_ModelSearch> {
  // Keep the exact draft ID first, preserving provider order for the rest.
  // An absent choice is informational and never becomes a catalog result.
  late final _current = widget.current.isEmpty
      ? -1
      : widget.models.indexWhere((model) => model.id == widget.current);
  late final _ordered = _current <= 0
      ? widget.models
      : [
          widget.models[_current],
          ...widget.models.take(_current),
          ...widget.models.skip(_current + 1),
        ];
  late List<TranslationModel> visible = _ordered;
  final scroll = ScrollController(keepScrollOffset: false);
  final queryController = TextEditingController();

  @override
  void dispose() {
    queryController.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final query = value.trim().toLowerCase();
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      visible = query.isEmpty
          ? _ordered
          : _ordered
                .where(
                  (entry) =>
                      entry.name.toLowerCase().contains(query) ||
                      entry.id.toLowerCase().contains(query),
                )
                .toList(growable: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final matches = visible;
    final unlisted = widget.current.isNotEmpty && _current < 0;
    void choose(TranslationModel entry) {
      if (!mounted ||
          !identical(matches, visible) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      Navigator.pop(context, entry.id);
    }

    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.provider.localizedLabel(s)),
          leading: const CloseButton(),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(Space.md),
                child: TextField(
                  key: const Key('models-filter'),
                  controller: queryController,
                  autofocus: true,
                  onChanged: _filter,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (value) {
                    if (value.trim().isNotEmpty && matches.length == 1) {
                      choose(matches.single);
                    }
                  },
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: queryController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: s.clearSearch,
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              queryController.clear();
                              _filter('');
                            },
                          ),
                    labelText: s.search,
                  ),
                ),
              ),
              Expanded(
                child: CustomScrollView(
                  controller: scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    if (widget.previous)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.md,
                          ),
                          child: Text(s.libraryCarePreviousModels),
                        ),
                      ),
                    if (unlisted)
                      SliverToBoxAdapter(
                        child: ListTile(
                          title: Text(s.libraryCareModelUnlisted),
                          subtitle: Text(
                            widget.current,
                            textDirection: TextDirection.ltr,
                          ),
                        ),
                      ),
                    if (matches.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: Text(s.noResultsFound)),
                      )
                    else
                      SliverList.builder(
                        itemCount: matches.length,
                        itemBuilder: (context, index) {
                          final entry = matches[index];
                          final selected = widget.current == entry.id;
                          return ListTile(
                            title: Text(
                              entry.name.isEmpty ? entry.id : entry.name,
                              textDirection:
                                  entry.name.isEmpty || entry.name == entry.id
                                  ? TextDirection.ltr
                                  : null,
                            ),
                            subtitle:
                                entry.name.isEmpty || entry.name == entry.id
                                ? null
                                : Text(
                                    entry.id,
                                    textDirection: TextDirection.ltr,
                                  ),
                            selected: selected,
                            trailing: selected
                                ? Icon(Icons.check, semanticLabel: s.selected)
                                : null,
                            onTap: () => choose(entry),
                          );
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
