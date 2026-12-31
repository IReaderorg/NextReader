part of 'editors.dart';

class _CleanupPresets extends StatefulWidget {
  const _CleanupPresets({required this.tools});
  final RuleTools tools;

  @override
  State<_CleanupPresets> createState() => _CleanupPresetsState();
}

class _CleanupPresetsState extends State<_CleanupPresets> {
  late Future<List<TextRule>> _presets = widget.tools.cleanupPresets();

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return FutureBuilder(
      future: _presets,
      builder: (context, result) {
        final rows = result.data;
        if (result.hasError) {
          return EmptyPanel(
            title: s.readingRuleLoadFailed,
            message: s.readingRuleLoadHint,
            action: TextButton(
              onPressed: () =>
                  setState(() => _presets = widget.tools.cleanupPresets()),
              child: Text(s.retry),
            ),
          );
        }
        if (rows == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListView(
          padding: Space.sheet,
          shrinkWrap: true,
          children: [
            Text(
              s.cleanupPresets,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: Space.md),
            Text(s.cleanupHint),
            for (final preset in rows)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(switch (preset.id) {
                  'navigation' => s.cleanupNavigation,
                  'promotion' => s.cleanupPromotion,
                  'watermark' => s.cleanupWatermark,
                  'brackets' => s.cleanupBrackets,
                  _ => preset.source,
                }),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.pop(context, preset),
              ),
          ],
        );
      },
    );
  }
}

typedef _RuleSetScope = ({
  RuleSetPreview store,
  int? bookId,
  String? bookTitle,
  bool glossary,
  int revision,
});

Future<void> showRuleSetPreview(
  BuildContext context,
  RuleSetPreview preview, {
  required int? bookId,
  required String? bookTitle,
  required bool glossary,
  required int revision,
  String sample = '',
  ValueChanged<String>? onSample,
}) async {
  await sheet<void>(
    context,
    RuleDraftGuard(
      child: _RulePreview(
        scope: (
          store: preview,
          bookId: bookId,
          bookTitle: bookTitle,
          glossary: glossary,
          revision: revision,
        ),
        sample: sample,
        onSample: onSample,
      ),
    ),
  );
}

void showRulePreview(
  BuildContext context,
  RuleTools tools,
  TextRule entry, {
  int? revision,
  String? bookTitle,
  bool startInContext = false,
  String sample = '',
  ValueChanged<String>? onSample,
}) {
  final Object capability = tools;
  sheet<void>(
    context,
    RuleDraftGuard(
      child: _RulePreview(
        tools: tools,
        entry: entry,
        startInContext: startInContext,
        scope: revision != null && capability is RuleSetPreview
            ? (
                store: capability,
                bookId: entry.bookId,
                bookTitle: bookTitle,
                glossary: entry.kind == RuleKind.glossary,
                revision: revision,
              )
            : null,
        sample: sample,
        onSample: onSample,
      ),
    ),
  );
}

class _RulePreview extends StatefulWidget {
  const _RulePreview({
    this.tools,
    this.entry,
    this.startInContext = false,
    required this.scope,
    required this.sample,
    required this.onSample,
  });
  final RuleTools? tools;
  final TextRule? entry;
  final bool startInContext;
  final _RuleSetScope? scope;
  final String sample;
  final ValueChanged<String>? onSample;

  @override
  State<_RulePreview> createState() => _RulePreviewState();
}

typedef _PreviewResult = ({String? saved, String? output, RuleIssue? error});

class _RulePreviewState extends State<_RulePreview> {
  late final _text = TextEditingController(text: widget.sample);
  final _resultStart = GlobalKey();
  late bool _inContext =
      widget.entry == null || widget.startInContext && widget.scope != null;
  bool _tooLong = false;
  bool _busy = false;
  int _revision = 0;
  _PreviewResult? _result;

  void _invalidate() {
    _revision++;
    _result = null;
  }

  // Reject the whole edit rather than previewing a truncated sample.
  static bool _fits(String text) =>
      text.length <= 8192 && utf8.encode(text).length <= 8192;

  void _select(bool inContext) {
    if (_inContext == inContext) return;
    setState(() {
      _inContext = inContext;
      _invalidate();
    });
  }

  Future<void> _preview() async {
    if (_busy || _tooLong || ModalRoute.isCurrentOf(context) != true) return;
    final sample = _text.text;
    if (sample.isEmpty) return;
    if (!_fits(sample)) {
      setState(() => _tooLong = true);
      return;
    }
    FocusScope.of(context).unfocus();
    final entry = widget.entry;
    final scope = _inContext ? widget.scope : null;
    setState(() {
      _invalidate();
      _busy = true;
    });
    final revision = _revision;
    bool current() =>
        mounted &&
        revision == _revision &&
        sample == _text.text &&
        ModalRoute.isCurrentOf(context) == true;
    String? saved;
    try {
      final String output;
      if (scope != null) {
        Future<String> run(TextRule? draft) => scope.store.previewRuleSet(
          sample,
          bookId: scope.bookId,
          glossary: scope.glossary,
          draft: draft,
          revision: scope.revision,
        );
        if (entry != null) {
          saved = await run(null);
          if (!current()) return;
        }
        output = await run(entry);
      } else {
        // Single-rule preview tests even a disabled rule in isolation.
        final single = entry!;
        output = await widget.tools!.previewRule(
          single.enabled ? single : single.toggle(),
          sample,
        );
      }
      if (current()) _result = (saved: saved, output: output, error: null);
    } catch (error) {
      if (!current()) return;
      final issue = error is RuleFailure ? error.issue : RuleIssue.storage;
      _result = (
        saved: issue == RuleIssue.stale ? null : saved,
        output: null,
        error: issue,
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_result != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!current() || _tooLong) return;
            final start = _resultStart.currentContext;
            if (start != null) {
              Scrollable.ensureVisible(
                start,
                alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
              );
            }
          });
        }
      }
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final entry = widget.entry;
    final scope = widget.scope;
    final action = _inContext ? s.libraryCarePreviewEnabled : s.cleanupPreview;
    final result = _result;
    final Object? owner = _inContext ? scope?.store : widget.tools;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final revision = _revision;
    final session = security?.coverSession;
    final private = reading?.incognito;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(action, style: Theme.of(context).textTheme.titleLarge),
          ),
          const SizedBox(height: Space.md),
          if (entry != null && scope != null) ...[
            Wrap(
              spacing: Space.sm,
              children: [
                ChoiceChip(
                  label: Text(s.libraryCareRuleOnly),
                  selected: !_inContext,
                  onSelected: (_) => _select(false),
                ),
                ChoiceChip(
                  label: Text(s.libraryCareRuleSet),
                  selected: _inContext,
                  onSelected: (_) => _select(true),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
          ],
          if (_inContext && scope != null) ...[
            Text(
              scope.glossary
                  ? s.libraryCareGlossaryPass
                  : s.libraryCareCleanupPass,
            ),
            const SizedBox(height: Space.sm),
            Text(
              scope.bookId == null
                  ? s.libraryCareGlobalRules
                  : s.libraryCareBookRules,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (scope.bookId != null && scope.bookTitle != null)
              MetadataLabel(scope.bookTitle!, maxLines: 3),
            if (entry != null)
              Text(
                entry.enabled
                    ? s.libraryCareDraftIncluded
                    : s.libraryCareDraftSkipped,
              ),
          ] else
            Text(s.cleanupPrivate),
          if (entry != null && entry.source.isNotEmpty) ...[
            const SizedBox(height: Space.sm),
            SelectableText(entry.source),
          ],
          const SizedBox(height: Space.md),
          TextField(
            autofocus: widget.sample.isEmpty,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            controller: _text,
            minLines: 3,
            maxLines: 7,
            inputFormatters: [
              TextInputFormatter.withFunction((oldValue, next) {
                final rejected = !_fits(next.text);
                if (rejected != _tooLong) {
                  // A rejected paste leaves the reviewed sample untouched.
                  // Only an accepted text change invalidates its result.
                  setState(() => _tooLong = rejected);
                }
                return rejected ? oldValue : next;
              }),
            ],
            decoration: InputDecoration(
              labelText: s.cleanupSample,
              errorText: _tooLong ? s.libraryCareSampleLimit : null,
              errorMaxLines: 5,
              suffixIcon: _tooLong
                  ? IconButton(
                      tooltip: s.close,
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => _tooLong = false),
                    )
                  : null,
            ),
            onChanged: (value) {
              widget.onSample?.call(value);
              setState(_invalidate);
            },
          ),
          FilledButton(
            onPressed: _busy || _tooLong || _text.text.isEmpty
                ? null
                : _preview,
            child: Text(action),
          ),
          const SizedBox(height: Space.md),
          if (_busy)
            const LoadingBar()
          else if (_text.text.isEmpty && !_tooLong)
            Text(s.libraryCareEnterSample)
          else if (result != null)
            _PreviewComparison(
              key: ValueKey((revision, security, session, reading, private)),
              start: _resultStart,
              original: _text.text,
              result: result,
              reader: owner is RuleChangeReader ? owner : null,
              current: () =>
                  mounted &&
                  revision == _revision &&
                  security?.sealed != true &&
                  security?.coverSession == session &&
                  reading?.incognito == private &&
                  ModalRoute.isCurrentOf(context) == true,
            ),
        ],
      ),
    );
  }
}

enum _PreviewPane { original, saved, output }

class _PreviewComparison extends StatefulWidget {
  const _PreviewComparison({
    super.key,
    required this.start,
    required this.original,
    required this.result,
    required this.reader,
    required this.current,
  });

  final GlobalKey start;
  final String original;
  final _PreviewResult result;
  final RuleChangeReader? reader;
  final bool Function() current;

  @override
  State<_PreviewComparison> createState() => _PreviewComparisonState();
}

class _PreviewComparisonState extends State<_PreviewComparison>
    with WidgetsBindingObserver {
  // Keep only scroll offsets, scoped to this one result. Rules may remove
  // entire lines, so positions in different panes need not correspond.
  final _offsets = PageStorageBucket();
  _PreviewPane? _selected;
  List<RuleChange>? _blocks;
  int _index = 0;
  bool _reviewing = false;
  bool _pending = false;
  RuleIssue? _issue;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached && mounted && _reviewing) {
      setState(() => _reviewing = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _reviewChanges() async {
    final reader = widget.reader;
    final before = widget.result.saved ?? widget.original;
    final after = widget.result.output;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (reader == null ||
        _pending ||
        _reviewing ||
        !widget.current() ||
        lifecycle != null && lifecycle != AppLifecycleState.resumed ||
        after == null ||
        after == before ||
        widget.result.error != null) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _issue = null;
      _reviewing = true;
      _pending = _blocks == null;
    });
    if (!_pending) return;
    WidgetsBinding.instance.addObserver(this);
    bool current() =>
        mounted &&
        _reviewing &&
        widget.current() &&
        identical(reader, widget.reader);
    try {
      final blocks = await reader.ruleChanges(before, after);
      if (current()) _blocks = blocks;
    } catch (error) {
      if (current()) {
        _issue = error is RuleFailure ? error.issue : RuleIssue.storage;
      }
    } finally {
      WidgetsBinding.instance.removeObserver(this);
      if (mounted) {
        setState(() {
          _pending = false;
          if (_blocks == null) _reviewing = false;
        });
      }
    }
  }

  Widget _changes(AppStrings s) {
    final blocks = _blocks;
    final draft = widget.result.saved != null;
    void back() => setState(() => _reviewing = false);
    Widget passage(String label, int line, String text, String empty) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            s.communityPair(label, s.libraryCareChangeLine(line)),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: Space.xs),
        if (text.isEmpty) Text(empty) else SelectableText(text),
      ],
    );
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              BackButton(onPressed: back),
              if (blocks != null && blocks.isNotEmpty) ...[
                TextButton(
                  onPressed: _index == 0
                      ? null
                      : () => setState(() => _index--),
                  child: Text(s.optionsPrevious),
                ),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    s.libraryCareChangePosition(_index + 1, blocks.length),
                  ),
                ),
                TextButton(
                  onPressed: _index + 1 == blocks.length
                      ? null
                      : () => setState(() => _index++),
                  child: Text(s.next),
                ),
              ],
            ],
          ),
          if (blocks == null)
            const LoadingBar()
          else if (blocks.isEmpty)
            Text(s.libraryCareNoChangeBlocks)
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .45,
              ),
              child: SingleChildScrollView(
                key: ValueKey(_index),
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    passage(
                      draft ? s.libraryCareSavedOutput : s.readingFlowOriginal,
                      blocks[_index].beforeLine,
                      blocks[_index].before,
                      s.libraryCareChangeInserted,
                    ),
                    const Divider(height: Space.section),
                    passage(
                      draft ? s.libraryCareDraftOutput : s.pluginOutput,
                      blocks[_index].afterLine,
                      blocks[_index].after,
                      s.libraryCareChangeDeleted,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_reviewing) return _changes(s);
    final result = widget.result;
    final saved = result.saved;
    final same = saved != null && saved == result.output;
    final active =
        _selected ??
        (same || result.output == null
            ? _PreviewPane.saved
            : _PreviewPane.output);
    final text = switch (active) {
      _PreviewPane.original => widget.original,
      _PreviewPane.saved => saved,
      _PreviewPane.output => result.output,
    };
    Widget choice(_PreviewPane pane, String label) => ChoiceChip(
      label: Text(label),
      selected: active == pane,
      onSelected: (value) {
        if (value) setState(() => _selected = pane);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: widget.start,
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (result.error case final issue?)
                Text(
                  issue.message(s),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              else if (same)
                Text(s.libraryCareSameOutput),
              if (text != null)
                Wrap(
                  spacing: Space.sm,
                  children: [
                    choice(_PreviewPane.original, s.readingFlowOriginal),
                    if (saved != null)
                      choice(_PreviewPane.saved, s.libraryCareSavedOutput),
                    if (result.output != null && !same)
                      choice(
                        _PreviewPane.output,
                        saved == null
                            ? s.pluginOutput
                            : s.libraryCareDraftOutput,
                      ),
                    if (widget.reader != null &&
                        result.error == null &&
                        result.output != null &&
                        result.output != (saved ?? widget.original) &&
                        _issue != RuleIssue.unsupported)
                      TextButton(
                        onPressed: _pending ? null : _reviewChanges,
                        child: Text(s.libraryCareReviewChanges),
                      ),
                  ],
                ),
              if (_issue case final issue?)
                Text(switch (issue) {
                  RuleIssue.unsupported => s.libraryCareChangeUpgrade,
                  RuleIssue.tooLong ||
                  RuleIssue.expansion ||
                  RuleIssue.stale => issue.message(s),
                  _ => s.libraryCareChangeFailed,
                }),
              if (text != null && active != _PreviewPane.original)
                if (text.isEmpty)
                  Text(s.cleanupEmpty)
                else if (text == widget.original)
                  Text(s.cleanupUnchanged),
            ],
          ),
        ),
        if (text != null && text.isNotEmpty) ...[
          const SizedBox(height: Space.sm),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .45,
            ),
            child: PageStorage(
              bucket: _offsets,
              child: SingleChildScrollView(
                key: PageStorageKey<_PreviewPane>(active),
                primary: false,
                child: SelectableText(text),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
