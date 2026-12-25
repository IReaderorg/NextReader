import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'speech_messages.dart';

Future<SpeechServer?> showAudioCache(
  BuildContext context, {
  Narration? chapter,
  SpeechServer? server,
}) => Navigator.of(context).push<SpeechServer>(
  MaterialPageRoute(builder: (_) => _CachePage(chapter, server)),
);

class _CachePage extends StatefulWidget {
  const _CachePage(this.chapter, this.server);
  final Narration? chapter;
  final SpeechServer? server;

  @override
  State<_CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<_CachePage> {
  final _cache = createSpeechCache();
  int? _bytes;
  int _completed = 0, _total = 0;
  bool _busy = false, _downloading = false, _saved = false;
  SpeechIssue? _issue;

  @override
  void initState() {
    super.initState();
    _run(clear: false);
  }

  @override
  void dispose() {
    _cache.cancel();
    super.dispose();
  }

  Future<bool> _confirm({required bool clear}) async {
    final s = context.l10n;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: Text(clear ? s.listeningClear : s.listeningDownload),
            content: clear
                ? Text(s.listeningClearHint)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.chapter!.title),
                      const SizedBox(height: Space.md),
                      Text(s.listeningConsent),
                      if (widget.server!.kind == ServerKind.openai &&
                          widget.server!.address.startsWith('https://'))
                        Text(s.listeningKeyUse),
                      const SizedBox(height: Space.md),
                      SelectableText(
                        widget.server!.address,
                        textDirection: TextDirection.ltr,
                      ),
                    ],
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(clear ? s.remove : s.download),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _run({bool clear = false, bool download = false}) async {
    if (_busy) return;
    if (clear || download) {
      if (!await _confirm(clear: clear) || !mounted) return;
    }
    setState(() {
      _busy = true;
      _downloading = download;
      _completed = _total = 0;
      _issue = null;
      if (clear || download) _saved = false;
    });
    try {
      if (download) {
        await _cache.download(widget.server!, widget.chapter!.text, (
          done,
          total,
        ) {
          if (!mounted) return;
          setState(() {
            _completed = done;
            _total = total;
          });
        });
        _saved = true;
      }
    } on SynthesisFailure catch (failure) {
      _issue = failure.issue;
    } finally {
      try {
        _bytes = await _cache.size(clear: clear);
      } on SynthesisFailure catch (failure) {
        _issue ??= failure.issue;
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _downloading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final chapter = widget.chapter;
    final server = widget.server;
    final issue = _issue;
    final bytes = _bytes;
    return Scaffold(
      appBar: AppBar(title: Text(s.listeningCache)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: Space.sheet,
              children: [
                if (chapter != null) ...[
                  Text(
                    chapter.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: Space.md),
                  if (server == null ||
                      !chapter.remember ||
                      !speechServersSupported)
                    Text(s.listeningUnsupported)
                  else ...[
                    Text(server.address, textDirection: TextDirection.ltr),
                    Text(s.listeningOfflineHint),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.listeningOffline),
                      value: server.offline,
                      onChanged: _busy
                          ? null
                          : (v) =>
                                Navigator.pop(context, server.withOffline(v)),
                    ),
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _run(download: true),
                      icon: const Icon(Icons.download_rounded),
                      label: Text(s.listeningDownload),
                    ),
                    if (_saved)
                      TextButton(
                        onPressed: () =>
                            Navigator.pop(context, server.withOffline(true)),
                        child: Text(s.listeningUseOffline),
                      ),
                  ],
                  const Divider(height: Space.xl),
                ] else
                  Text(s.listeningFromPlayer),
                if (_busy) ...[
                  LinearProgressIndicator(
                    value: _total == 0 ? null : _completed / _total,
                    semanticsLabel: s.loading,
                  ),
                  if (_downloading)
                    TextButton(onPressed: _cache.cancel, child: Text(s.cancel)),
                ],
                if (issue != null)
                  Text(
                    issue == SpeechIssue.tooLarge
                        ? s.listeningLimit
                        : issue.message(s),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ActionTile(
                  icon: Icons.delete_outline,
                  title: s.listeningClear,
                  subtitle: bytes == null
                      ? s.listeningClearHint
                      : s.listeningCacheSize((bytes / 1024).ceil()),
                  onTap: _busy || bytes == 0 ? null : () => _run(clear: true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
