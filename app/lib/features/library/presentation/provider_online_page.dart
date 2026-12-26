part of 'provider_links_page.dart';

/// Catalog access requires a tap. Chapter bodies have their own bounded,
/// explicit review even when the chapter numbers happen to agree.
class _ProviderOnlinePage extends StatefulWidget {
  const _ProviderOnlinePage({
    required this.owner,
    required this.source,
    required this.edition,
    required this.repository,
  });

  final ProviderLinksPage owner;
  final Source source;
  final ProviderEdition edition;
  final ProviderOnlineRepository repository;

  @override
  State<_ProviderOnlinePage> createState() => _ProviderOnlinePageState();
}

class _ProviderOnlinePageState extends State<_ProviderOnlinePage> {
  ProviderOnlinePlan? _plan;
  Map<int, int?> _choices = const {};
  final _selected = <int>{};
  StreamSubscription<void>? _changes;
  SecurityController? _security;
  int? _session;
  int _revision = 0;
  int _start = 0;
  bool _ready = false;
  bool _paused = false;
  SourceIssue? _sourceIssue;
  ProviderLinkIssue? _issue;
  Future<void> Function()? _cancel;

  bool get _busy => _cancel != null;

  bool get _permitted {
    if (!mounted ||
        _paused ||
        widget.owner.settings.incognito ||
        _security?.sealed == true ||
        _security?.coverSession != _session) {
      return false;
    }
    final entry = widget.owner.registry.find(widget.source.id);
    return entry != null &&
        entry.enabled &&
        !entry.source.extractorOnly &&
        identical(entry.source, widget.source);
  }

  @override
  void initState() {
    super.initState();
    _changes = widget.owner.registry.changes.listen((_) => _changed());
    widget.owner.settings.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    if (!_ready) {
      _ready = true;
      _security = security;
      _session = security?.coverSession;
    }
    if (!identical(_security, security) || !_permitted) _stop();
  }

  void _changed() {
    if (mounted && !_permitted && !_paused) setState(_stop);
  }

  void _stop() {
    _paused = true;
    _revision++;
    unawaited(_cancel?.call());
    _cancel = null;
    _plan = null;
    _choices = const {};
    _selected.clear();
  }

  @override
  void dispose() {
    _stop();
    unawaited(_changes?.cancel());
    widget.owner.settings.removeListener(_changed);
    super.dispose();
  }

  bool _current(int revision) => revision == _revision && _permitted;

  void _fail(Object error) {
    _plan = null;
    _selected.clear();
    _sourceIssue = error is SourceFailure ? error.issue : null;
    _issue = _sourceIssue == null ? ProviderLinkFailure.reason(error) : null;
  }

  Future<void> _preview(int start, Map<int, int?> choices) async {
    if (_busy || !_permitted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final revision = ++_revision;
    final request = widget.repository.previewOnline(
      source: widget.source,
      bookId: widget.owner.book.id,
      editionKey: widget.edition.key,
      start: start,
      choices: choices,
      approved: () => _current(revision),
    );
    setState(() {
      _start = start;
      _choices = choices;
      _cancel = request.cancel;
      _selected.clear();
      _issue = null;
      _sourceIssue = null;
    });
    try {
      final result = await request.result;
      if (_current(revision)) _plan = result;
    } catch (error) {
      if (_current(revision)) _fail(error);
    } finally {
      if (mounted && revision == _revision) setState(() => _cancel = null);
    }
  }

  Future<void> _apply(ProviderOnlinePlan plan) async {
    if (_busy ||
        !_permitted ||
        _selected.isEmpty ||
        !identical(plan, _plan) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final s = context.l10n;
    final selected = [
      for (final row in plan.rows)
        if (row.targetIndex != null &&
            row.reason != 'protected' &&
            _selected.contains(row.index))
          row.index,
    ];
    if (selected.length != _selected.length) return;
    final approved = await confirmReaderAction(
      context,
      s.providerOnlineTitle,
      [
        s.bookFlowLibraryBook(widget.owner.book.id, widget.owner.book.title),
        s.bookFlowCopyFrom(plan.providerTitle),
        widget.source.name,
        _summary(s, widget.edition),
        s.providerOnlineApprove,
        for (final (slot, row) in plan.rows.indexed)
          if (selected.contains(row.index))
            s.bookFlowChapterPair(
              row.index + 1,
              row.title,
              row.targetIndex! + 1,
              plan.targetTitles[slot],
            ),
        s.providerRecoverMixed,
        widget.source.effectiveOrigins.join('\n'),
      ].join('\n\n'),
      action: s.providerOnlineDownload(s.formatNumber(selected.length)),
    );
    if (!mounted ||
        !approved ||
        !_permitted ||
        !identical(plan, _plan) ||
        selected.length != _selected.length ||
        !selected.every(_selected.contains) ||
        ModalRoute.of(context)?.isCurrent != true ||
        _busy) {
      return;
    }
    final revision = ++_revision;
    final refresh = widget.owner.onRecovered;
    final request = plan.apply(selected, () => _current(revision));
    setState(() {
      _cancel = request.cancel;
    });
    try {
      await request.result;
      refresh?.call();
      if (!mounted || !_current(revision)) return;
      notify(context, context.l10n.providerRecoverDone(selected.length));
      // Leave remaining gaps available for another explicit selection.
      _selected.clear();
      _choices = const {};
      _plan = null;
      if (selected.length == plan.rows.length) {
        final next = plan.nextStart;
        if (next == null) {
          Navigator.pop(context);
        } else {
          _start = next;
        }
      }
    } catch (error) {
      if (_current(revision)) _fail(error);
    } finally {
      if (mounted && revision == _revision) {
        setState(() {
          _cancel = null;
        });
      }
    }
  }

  Future<void> _adjust(ProviderOnlinePlan plan, MigrationRow row) async {
    if (_busy || !_permitted) return;
    final s = context.l10n;
    final count = s.formatNumber(plan.targetCount);
    int? number;
    final values = await showInputPrompt(
      context,
      title: row.title,
      hint: s.providerOnlineAdjustHint,
      action: s.providerOnlineLoad,
      fields: [
        PromptField(
          'chapter',
          s.providerOnlineTarget(count),
          initial: row.targetIndex == null
              ? ''
              : (row.targetIndex! + 1).toString(),
          keyboardType: TextInputType.number,
        ),
      ],
      submit: (fields) async {
        final value = fields.single.trim();
        number = null;
        if (value.isEmpty) return;
        final parsed = int.tryParse(value);
        if (parsed == null || parsed <= 0 || parsed > plan.targetCount) {
          throw const FormatException();
        }
        number = parsed;
      },
      errorText: (strings, _) => strings.providerOnlineInvalidTarget(count),
    );
    if (values == null || !_permitted || !identical(plan, _plan)) return;
    final choices = Map.of(_choices);
    if (number == null) {
      choices.remove(row.index);
    } else {
      choices[row.index] = number! - 1;
    }
    await _preview(_start, choices);
  }

  Widget _recipient(AppStrings s, ProviderOnlinePlan? plan) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          s.bookFlowLibraryBook(widget.owner.book.id, widget.owner.book.title),
          style: text.titleLarge,
        ),
        const SizedBox(height: Space.md),
        Text(
          s.bookFlowCopyFrom(plan?.providerTitle ?? widget.edition.title),
          style: text.titleMedium,
        ),
        Text('${widget.source.name} · ${_summary(s, widget.edition)}'),
        const SizedBox(height: Space.sm),
        if (plan == null) ...[
          Text(s.providerOnlineBefore),
          const SizedBox(height: Space.sm),
          for (final site in widget.source.effectiveOrigins)
            Text(site, textDirection: TextDirection.ltr, style: text.bodySmall),
        ] else if (plan.rows.isEmpty)
          Text(s.providerRecoverEmpty)
        else ...[
          Text(s.providerRecoverCount(plan.matched, plan.unmatched)),
          const SizedBox(height: Space.sm),
          Text(s.providerOnlineGuidance),
        ],
        const SizedBox(height: Space.md),
      ],
    );
  }

  Widget _match(AppStrings s, ProviderOnlinePlan plan, int index) {
    final row = plan.rows[index];
    final selected = _selected.contains(row.index);
    final target = row.targetIndex;
    final enabled =
        !_busy &&
        target != null &&
        row.reason != 'protected' &&
        (selected || _selected.length < 8);
    final canEdit =
        !_busy &&
        _selected.isEmpty &&
        row.reason != 'protected' &&
        plan.targetCount > 0;
    return Row(
      children: [
        Expanded(
          child: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(s.healthChapterTitle(row.index + 1, row.title)),
            subtitle: Text(
              [
                if (target != null)
                  s.migrationMatched(
                    s.healthChapterTitle(target + 1, plan.targetTitles[index]),
                  ),
                _recoveryReason(s, row.reason),
              ].join('\n'),
            ),
            value: selected,
            onChanged: !enabled
                ? null
                : (value) => setState(() {
                    if (_busy || !_permitted || !identical(plan, _plan)) return;
                    if (value == true) {
                      if (_selected.length >= 8) return;
                      _selected.add(row.index);
                    } else {
                      _selected.remove(row.index);
                    }
                  }),
          ),
        ),
        if (canEdit)
          IconButton(
            tooltip: s.providerOnlineAdjust,
            onPressed: () => _adjust(plan, row),
            icon: const Icon(Icons.edit_outlined),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final plan = _plan;
    final error =
        _sourceIssue?.label(s) ??
        (_issue == null ? null : _recoveryIssue(s, _issue!));
    return Scaffold(
      appBar: AppBar(title: Text(s.providerOnlineTitle)),
      body: SafeArea(
        child: !_permitted
            ? Center(
                child: Padding(
                  padding: Space.sheet,
                  child: Text(s.providerRecoverStale),
                ),
              )
            : Column(
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  Expanded(
                    child: ListView.builder(
                      key: ValueKey(_start),
                      padding: Space.sheet,
                      itemCount: (plan?.rows.length ?? 0) + 2,
                      itemBuilder: (context, index) {
                        if (index == 0) return _recipient(s, plan);
                        if (plan != null && index <= plan.rows.length) {
                          return _match(s, plan, index - 1);
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (error != null) ...[
                              Text(
                                error,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                            ],
                            if (plan == null && !_busy)
                              FilledButton.icon(
                                icon: const Icon(Icons.compare_arrows_rounded),
                                onPressed: () => _preview(_start, _choices),
                                label: Text(s.providerOnlineLoad),
                              ),
                            if (plan?.nextStart case final next?) ...[
                              if (_selected.isNotEmpty)
                                Text(s.providerOnlineNextHint),
                              TextButton(
                                onPressed: _busy || _selected.isNotEmpty
                                    ? null
                                    : () => _preview(next, const {}),
                                child: Text(s.providerOnlineNext),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ),
                  if (_busy || _selected.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: SizedBox(
                        width: double.infinity,
                        child: _busy
                            ? OutlinedButton(
                                onPressed: () => Navigator.maybePop(context),
                                child: Text(s.cancel),
                              )
                            : FilledButton.icon(
                                onPressed: plan == null
                                    ? null
                                    : () => _apply(plan),
                                icon: const Icon(Icons.download_outlined),
                                label: Text(
                                  s.providerOnlineDownload(
                                    s.formatNumber(_selected.length),
                                  ),
                                ),
                              ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
