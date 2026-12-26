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

void showRulePreview(
  BuildContext context,
  RuleTools tools,
  TextRule entry, {
  String sample = '',
  ValueChanged<String>? onSample,
}) {
  sheet<void>(
    context,
    _RulePreview(
      tools: tools,
      entry: entry.enabled ? entry : entry.toggle(),
      sample: sample,
      onSample: onSample,
    ),
  );
}

class _RulePreview extends StatefulWidget {
  const _RulePreview({
    required this.tools,
    required this.entry,
    required this.sample,
    required this.onSample,
  });
  final RuleTools tools;
  final TextRule entry;
  final String sample;
  final ValueChanged<String>? onSample;

  @override
  State<_RulePreview> createState() => _RulePreviewState();
}

class _RulePreviewState extends State<_RulePreview> {
  late final _text = TextEditingController(text: widget.sample);
  Future<String>? _result;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.cleanupPreview, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Space.md),
          Text(s.cleanupPrivate),
          const SizedBox(height: Space.sm),
          SelectableText(widget.entry.source),
          const SizedBox(height: Space.md),
          TextField(
            autofocus: widget.sample.isEmpty,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            controller: _text,
            minLines: 3,
            maxLines: 7,
            maxLength: 4096,
            decoration: InputDecoration(labelText: s.cleanupSample),
            onChanged: (value) {
              widget.onSample?.call(value);
              if (_result != null) setState(() => _result = null);
            },
          ),
          FutureBuilder<String>(
            future: _result,
            builder: (context, result) {
              final busy = result.connectionState == ConnectionState.waiting;
              final output = result.data;
              final error = result.error;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () {
                            FocusScope.of(context).unfocus();
                            setState(
                              () => _result = Future<String>.sync(
                                () => widget.tools.previewRule(
                                  widget.entry,
                                  _text.text,
                                ),
                              ),
                            );
                          },
                    child: Text(s.cleanupPreview),
                  ),
                  const SizedBox(height: Space.md),
                  if (busy) const LinearProgressIndicator(),
                  if (_result != null && !busy)
                    Semantics(
                      liveRegion: true,
                      child: error != null
                          ? Text(
                              (error is RuleFailure
                                      ? error.issue
                                      : RuleIssue.storage)
                                  .message(s),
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
