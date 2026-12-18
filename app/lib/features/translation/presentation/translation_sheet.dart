import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/reading_rules.dart';
import '../domain/translation_job.dart';
import '../domain/translation_settings.dart';
import 'editors.dart';

class TranslationSheet extends StatefulWidget {
  const TranslationSheet({
    super.key,
    required this.repository,
    required this.provider,
    required this.prepare,
    required this.bookId,
    required this.title,
    required this.text,
    this.onQueue,
  });
  final TranslationRepository repository;
  final TranslationProvider provider;
  final PrepareTranslation prepare;
  final int bookId;
  final String title;
  final String text;
  final void Function({required bool useGlossary, required String apiKey})?
  onQueue;

  @override
  State<TranslationSheet> createState() => _TranslationSheetState();
}

class _TranslationSheetState extends State<TranslationSheet> {
  final _key = TextEditingController();
  late Future<TranslationSettings> _settings = widget.repository.load();
  TranslationJob? _job;
  bool _busy = false;
  bool _closed = false;
  bool _useGlossary = true;
  int _done = 0;
  int _total = 0;
  TranslationIssue? _issue;

  void _abort() {
    _closed = true;
    _job?.cancel();
  }

  @override
  void dispose() {
    _abort();
    _key.dispose();
    super.dispose();
  }

  Future<void> _configure(TranslationServer? server) async {
    final changed = await configureServer(context, widget.repository, server);
    if (mounted && changed == true) {
      // Never reuse a key, partial result or approval with a different host.
      _key.clear();
      setState(() {
        _job = null;
        _issue = null;
        _settings = widget.repository.load();
      });
    }
  }

  Future<void> _translate(TranslationSettings settings) async {
    if (_busy || _closed) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _issue = null;
      _done = _total = 0;
    });
    try {
      final job = _job ??= await widget.prepare(
        settings,
        widget.bookId,
        widget.text,
        useGlossary: _useGlossary,
      );
      if (_closed || !mounted) return;
      final result = await job.run(
        widget.provider,
        apiKey: _key.text.trim(),
        onProgress: (done, total) {
          if (mounted && !_closed) {
            setState(() {
              _done = done;
              _total = total;
            });
          }
        },
      );
      if (!_closed && mounted) Navigator.pop(context, result);
    } on TranslationFailure catch (error) {
      _issue = error.issue;
    } on FormatException {
      _issue = TranslationIssue.tooLarge;
    } catch (_) {
      _issue = TranslationIssue.unavailable;
    } finally {
      if (mounted && !_closed) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _abort();
    },
    child: FutureBuilder<TranslationSettings>(
      future: _settings,
      builder: (context, result) {
        final data = result.data;
        final server = data?.server;
        final theme = Theme.of(context);
        final ready =
            result.connectionState == ConnectionState.done && server != null;
        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Translate chapter', style: theme.textTheme.titleLarge),
              const SizedBox(height: Space.sm),
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: Space.lg),
              if (result.hasError)
                const Text(
                  'Open Text & translation in settings to restore your configuration.',
                )
              else if (result.connectionState != ConnectionState.done)
                const LinearProgressIndicator()
              else if (_busy) ...[
                LinearProgressIndicator(
                  value: _total == 0 ? null : _done / _total,
                ),
                const SizedBox(height: Space.sm),
                Text(
                  _total == 0
                      ? 'Preparing chapter…'
                      : 'Translated $_done of $_total parts',
                ),
              ] else ...[
                ActionTile(
                  icon: Icons.translate_rounded,
                  title: server == null
                      ? 'Set up translation'
                      : '${server.provider.label} · ${server.source} → ${server.target}',
                  subtitle: server == null
                      ? 'Choose a translation engine'
                      : [
                          if (server.model.isNotEmpty) server.model,
                          server.endpoint.origin,
                        ].join(' · '),
                  onTap: () => _configure(server),
                ),
                if (server != null) ...[
                  const SizedBox(height: Space.md),
                  Text(
                    'Translate sends this chapter, with your replacements, to ${server.endpoint.origin}. '
                    'The server may retain it. Only continue if you trust it.',
                  ),
                  if (data!.rules.entries.any(
                    (entry) =>
                        entry.enabled &&
                        entry.kind == RuleKind.glossary &&
                        (entry.bookId == null || entry.bookId == widget.bookId),
                  ))
                    SwitchListTile(
                      title: const Text('Use glossary'),
                      contentPadding: EdgeInsets.zero,
                      value: _useGlossary,
                      onChanged: (value) => setState(() {
                        _job = null;
                        _issue = null;
                        _useGlossary = value;
                      }),
                    ),
                  const SizedBox(height: Space.md),
                  TextField(
                    key: const ValueKey('translation-key'),
                    controller: _key,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: null,
                    maxLength: 512,
                    decoration: const InputDecoration(
                      labelText: 'API key (optional)',
                      helperText: 'Used for this chapter only',
                      helperMaxLines: 2,
                      counterText: '',
                    ),
                  ),
                ],
              ],
              if (_issue case final issue?) ...[
                const SizedBox(height: Space.md),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _message(issue),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ],
              const SizedBox(height: Space.lg),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Space.sm,
                children: [
                  TextButton(
                    onPressed: () {
                      _abort();
                      Navigator.pop(context);
                    },
                    child: const Text('Cancel'),
                  ),
                  if (!_busy && ready && widget.onQueue != null)
                    FilledButton.tonal(
                      onPressed: () {
                        widget.onQueue!(
                          useGlossary: _useGlossary,
                          apiKey: _key.text.trim(),
                        );
                        notify(context, 'Queued chapter for translation');
                        Navigator.pop(context);
                      },
                      child: const Text('Queue'),
                    ),
                  if (!_busy && ready)
                    FilledButton(
                      onPressed: () => _translate(data!),
                      child: Text(_issue == null ? 'Translate' : 'Retry'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );

  String _message(TranslationIssue issue) => switch (issue) {
    TranslationIssue.cancelled => 'Translation cancelled.',
    TranslationIssue.timeout => 'The server took too long. Retry when ready.',
    TranslationIssue.rejected =>
      'Check the language codes and server settings.',
    TranslationIssue.credentials => 'Check the API key for this server.',
    TranslationIssue.busy => 'The server is busy. Wait a moment, then retry.',
    TranslationIssue.unavailable =>
      'Could not reach your server. Check its address and connection.',
    TranslationIssue.tooLarge =>
      'The chapter or translation exceeds the size limit.',
    TranslationIssue.badResponse =>
      'The server returned an incomplete translation.',
    TranslationIssue.empty => 'This chapter has no text left to translate.',
  };
}

class BatchTranslationSheet extends StatefulWidget {
  const BatchTranslationSheet({
    super.key,
    required this.repository,
    required this.bookId,
    required this.chapterCount,
  });

  final TranslationRepository repository;
  final int bookId;
  final int chapterCount;

  @override
  State<BatchTranslationSheet> createState() => _BatchTranslationSheetState();
}

class _BatchTranslationSheetState extends State<BatchTranslationSheet> {
  final _key = TextEditingController();
  late Future<TranslationSettings> _settings = widget.repository.load();
  bool _useGlossary = true;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _configure(TranslationServer? server) async {
    final changed = await configureServer(context, widget.repository, server);
    if (mounted && changed == true) {
      _key.clear();
      setState(() => _settings = widget.repository.load());
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<TranslationSettings>(
    future: _settings,
    builder: (context, result) {
      final data = result.data;
      final server = data?.server;
      final theme = Theme.of(context);
      final ready =
          result.connectionState == ConnectionState.done && server != null;
      final label = widget.chapterCount == 1
          ? '1 chapter'
          : '${widget.chapterCount} chapters';
      return SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Queue translation', style: theme.textTheme.titleLarge),
            const SizedBox(height: Space.sm),
            Text('Translate $label in the background queue.'),
            const SizedBox(height: Space.lg),
            if (result.hasError)
              const Text(
                'Open Text & translation in settings to restore your configuration.',
              )
            else if (result.connectionState != ConnectionState.done)
              const LinearProgressIndicator()
            else ...[
              ActionTile(
                icon: Icons.translate_rounded,
                title: server == null
                    ? 'Set up translation'
                    : '${server.provider.label} · ${server.source} → ${server.target}',
                subtitle: server == null
                    ? 'Choose a translation engine'
                    : [
                        if (server.model.isNotEmpty) server.model,
                        server.endpoint.origin,
                      ].join(' · '),
                onTap: () => _configure(server),
              ),
              if (server != null) ...[
                const SizedBox(height: Space.md),
                Text(
                  'Queueing sends these $label, with your rules applied, to '
                  '${server.endpoint.origin}. Only continue if you trust it.',
                ),
                if (data!.rules.entries.any(
                  (entry) =>
                      entry.enabled &&
                      entry.kind == RuleKind.glossary &&
                      (entry.bookId == null || entry.bookId == widget.bookId),
                ))
                  SwitchListTile(
                    title: const Text('Use glossary'),
                    contentPadding: EdgeInsets.zero,
                    value: _useGlossary,
                    onChanged: (value) => setState(() => _useGlossary = value),
                  ),
                const SizedBox(height: Space.sm),
                TextField(
                  controller: _key,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLength: 256,
                  decoration: const InputDecoration(
                    labelText: 'API key (optional)',
                    helperText: 'Used for this batch only and never saved.',
                    counterText: '',
                  ),
                ),
              ],
            ],
            const SizedBox(height: Space.lg),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: Space.sm,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                if (ready)
                  FilledButton(
                    onPressed: () => Navigator.pop(context, (
                      useGlossary: _useGlossary,
                      apiKey: _key.text.trim(),
                    )),
                    child: Text('Queue $label'),
                  ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
