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
    _RulePreview(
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
  );
}

void showRulePreview(
  BuildContext context,
  RuleTools tools,
  TextRule entry, {
  int? revision,
  String? bookTitle,
  String sample = '',
  ValueChanged<String>? onSample,
}) {
  final Object capability = tools;
  sheet<void>(
    context,
    _RulePreview(
      tools: tools,
      entry: entry,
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
  );
}

class _RulePreview extends StatefulWidget {
  const _RulePreview({
    this.tools,
    this.entry,
    required this.scope,
    required this.sample,
    required this.onSample,
  });
  final RuleTools? tools;
  final TextRule? entry;
  final _RuleSetScope? scope;
  final String sample;
  final ValueChanged<String>? onSample;

  @override
  State<_RulePreview> createState() => _RulePreviewState();
}

typedef _PreviewResult = ({String? output, RuleIssue? error});

class _RulePreviewState extends State<_RulePreview> {
  late final _text = TextEditingController(text: widget.sample);
  late bool _inContext = widget.entry == null;
  bool _tooLong = false;
  Future<_PreviewResult>? _result;

  // Reject the whole edit rather than previewing a truncated sample.
  static bool _fits(String text) =>
      text.length <= 8192 && utf8.encode(text).length <= 8192;

  void _select(bool inContext) {
    if (_inContext == inContext) return;
    setState(() {
      _inContext = inContext;
      _result = null;
    });
  }

  void _preview() {
    final sample = _text.text;
    if (!_fits(sample)) {
      setState(() => _tooLong = true);
      return;
    }
    FocusScope.of(context).unfocus();
    final entry = widget.entry;
    final scope = widget.scope;
    final task = Future<String>.sync(() {
      if (_inContext && scope != null) {
        return scope.store.previewRuleSet(
          sample,
          bookId: scope.bookId,
          glossary: scope.glossary,
          draft: entry,
          revision: scope.revision,
        );
      }
      // Single-rule preview intentionally tests a disabled rule in isolation.
      final single = entry!;
      return widget.tools!.previewRule(
        single.enabled ? single : single.toggle(),
        sample,
      );
    });
    // Capture validation failures immediately, even before the next frame
    // attaches the result builder to the new request.
    final result = task.then<_PreviewResult>(
      (output) => (output: output, error: null),
      onError: (Object error) => (
        output: null,
        error: error is RuleFailure ? error.issue : RuleIssue.storage,
      ),
    );
    setState(() => _result = result);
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
                  setState(() {
                    _tooLong = rejected;
                    _result = null;
                  });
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
              if (_result != null) setState(() => _result = null);
            },
          ),
          FutureBuilder<_PreviewResult>(
            future: _result,
            builder: (context, result) {
              final busy = result.connectionState == ConnectionState.waiting;
              final output = result.data?.output;
              final error = result.data?.error;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed: busy || _tooLong ? null : _preview,
                    child: Text(action),
                  ),
                  const SizedBox(height: Space.md),
                  if (busy) const LinearProgressIndicator(),
                  if (_result != null && !busy)
                    Semantics(
                      liveRegion: true,
                      child: error != null
                          ? Text(
                              error.message(s),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            )
                          : output == null || output == _text.text
                          ? Text(s.cleanupUnchanged)
                          : output.isEmpty
                          ? Text(s.cleanupEmpty)
                          : SelectableText(output),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
