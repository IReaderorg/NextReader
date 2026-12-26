import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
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
  bool _confirming = false, _cancelling = false, _retryDownload = false;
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
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_bytes case final bytes?)
                        Text(s.listeningCacheSize((bytes / 1024).ceil())),
                      Text(s.listeningClearHint),
                    ],
                  )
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
    if (_busy || _confirming) return;
    if (clear || download) {
      final route = ModalRoute.of(context);
      final security = SecurityScope.maybeOf(context);
      final session = security?.coverSession;
      if (security?.sealed == true || route?.isCurrent != true) return;
      _confirming = true;
      try {
        if (!await _confirm(clear: clear) ||
            !mounted ||
            route?.isCurrent != true ||
            security?.sealed == true ||
            security?.coverSession != session) {
          return;
        }
      } finally {
        _confirming = false;
      }
    }
    setState(() {
      _busy = true;
      _downloading = download;
      _cancelling = false;
      if (clear || download) _retryDownload = false;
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
          if (!mounted || !_downloading || _cancelling) return;
          setState(() {
            _completed = done;
            _total = total;
          });
        });
        _saved = true;
      }
    } on SynthesisFailure catch (failure) {
      _issue = failure.issue;
      _retryDownload = download;
    } finally {
      if (mounted && download) setState(() => _downloading = false);
      try {
        _bytes = await _cache.size(clear: clear);
        if (_bytes == 0) _saved = false;
      } on SynthesisFailure catch (failure) {
        _bytes = null;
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
      appBar: AppBar(
        title: Text(s.listeningCache),
        actions: [
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy ? null : () => _run(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: Space.sheet,
              children: [
                if (bytes != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      s.listeningCacheSize((bytes / 1024).ceil()),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(height: Space.md),
                ],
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
                      icon: Icon(_retryDownload
                          ? Icons.refresh
                          : Icons.download_rounded),
                      label: Text(_retryDownload ? s.retry : s.listeningDownload),
                    ),
                    if (_saved)
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.offline_pin_outlined),
                        onPressed: _busy ? null : () =>
                            Navigator.pop(context, server.withOffline(true)),
                        label: Text(s.listeningUseOffline),
                      ),
                  ],
                  const Divider(height: Space.xl),
                ] else
                  Text(s.listeningFromPlayer),
                if (_busy) ...[
                  if (_downloading && _total > 0)
                    Text(s.downloadActiveProgress(_completed, _total)),
                  LinearProgressIndicator(
                    value: !_downloading || _total == 0
                        ? null
                        : _completed / _total,
                    semanticsLabel: _downloading ? s.listeningDownload : s.loading,
                  ),
                  if (_downloading)
                    TextButton(
                      onPressed: _cancelling
                          ? null
                          : () {
                              setState(() => _cancelling = true);
                              _cache.cancel();
                            },
                      child: Text(s.cancel),
                    ),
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
                if (!_busy && bytes == null)
                  TextButton.icon(
                    onPressed: () => _run(),
                    icon: const Icon(Icons.refresh),
                    label: Text(s.retry),
                  ),
                ActionTile(
                  icon: Icons.delete_outline,
                  title: s.listeningClear,
                  subtitle: s.listeningClearHint,
                  onTap: _busy || bytes == null || bytes == 0
                      ? null
                      : () => _run(clear: true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
