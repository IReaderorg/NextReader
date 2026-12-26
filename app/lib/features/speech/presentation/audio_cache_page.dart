import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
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

enum _CacheAction { refresh, download, remove, clear }

class _CachePageState extends State<_CachePage> with WidgetsBindingObserver {
  final _cache = createSpeechCache();
  final _progress = ValueNotifier<(int, int)>((0, 0));
  ChapterAudioCoverage? _coverage;
  int? _bytes;
  bool _busy = false, _downloading = false, _legacySaved = false;
  bool _cancelling = false, _retryDownload = false;
  SpeechIssue? _issue;
  SecurityController? _security;
  ReadingPreferences? _settings;
  ModalRoute<dynamic>? _route;
  DialogRoute<bool>? _review;
  int? _session;
  int _generation = 0;
  bool _foreground = true, _visible = false, _private = false;

  bool get _eligible =>
      !_private &&
      widget.chapter?.remember == true &&
      widget.chapter!.text.isNotEmpty &&
      widget.server != null &&
      speechServersSupported;

  ChapterSpeechCache? get _chapterCache => switch (_cache) {
    final ChapterSpeechCache cache when _eligible => cache,
    _ => null,
  };

  bool _current(int generation) =>
      mounted &&
      _generation == generation &&
      _visible &&
      _route?.isCurrent == true &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      (_settings?.incognito == true) == _private;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final changed = !identical(security, _security) ||
        !identical(settings, _settings) ||
        !identical(route, _route);
    if (changed) {
      _security?.removeListener(_sync);
      _settings?.removeListener(_sync);
      _security = security;
      _settings = settings;
      _route = route;
      _security?.addListener(_sync);
      _settings?.addListener(_sync);
    }
    _sync(reset: changed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync({bool reset = false}) {
    final session = _security?.coverSession;
    final incognito = _settings?.incognito == true;
    final allowed = _foreground && _security?.sealed != true;
    // Pushing our own consent dialog covers this route without changing
    // the reviewed selection. A privacy transition always revokes it.
    final visible = allowed && (_route?.isCurrent == true || _review != null);
    if (!reset && _visible == visible && incognito == _private &&
        session == _session) {
      return;
    }
    _invalidate();
    setState(() {
      _visible = allowed && _route?.isCurrent == true;
      _session = session;
      _private = incognito;
      _bytes = null;
      _coverage = null;
      _busy = _downloading = _legacySaved = _retryDownload = false;
      _issue = null;
    });
    if (_visible) unawaited(_run());
  }

  void _invalidate() {
    _generation++;
    _cache.cancel();
    final review = _review;
    _review = null;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _security?.removeListener(_sync);
    _settings?.removeListener(_sync);
    _invalidate();
    _progress.dispose();
    super.dispose();
  }

  String _status(AppStrings s, ChapterAudioCoverage coverage) =>
      s.listeningChapterCoverage(
        coverage.available,
        coverage.clips,
        (coverage.bytes / 1024).ceil(),
      );

  Future<bool> _confirm(
    _CacheAction action,
    ChapterAudioCoverage? reviewed,
  ) async {
    final s = context.l10n;
    final server = widget.server;
    final clear = action == _CacheAction.clear;
    final download = action == _CacheAction.download;
    final dialog = DialogRoute<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          clear
              ? s.listeningClear
              : download
              ? s.listeningDownload
              : s.listeningRemoveChapter,
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (clear) ...[
              if (_bytes case final bytes?)
                Text(s.listeningTotalCache((bytes / 1024).ceil())),
              Text(s.listeningClearHint),
            ] else if (server != null) ...[
              Text(widget.chapter!.title),
              if (reviewed != null) Text(_status(s, reviewed)),
              const SizedBox(height: Space.md),
              Text(download ? s.listeningConsent : s.listeningRemoveChapterHint),
              if (download && server.kind == ServerKind.openai &&
                  server.address.startsWith('https://'))
                Text(s.listeningKeyUse),
              const SizedBox(height: Space.md),
              if (server.speaker.isNotEmpty) Text(server.speaker),
              SelectableText(server.address, textDirection: TextDirection.ltr),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(download ? s.download : s.remove),
          ),
        ],
      ),
    );
    _review = dialog;
    try {
      return await Navigator.of(context, rootNavigator: true).push(dialog) ??
          false;
    } finally {
      if (identical(_review, dialog)) _review = null;
    }
  }

  Future<void> _run([_CacheAction action = _CacheAction.refresh]) async {
    if (_busy || _review != null || !_current(_generation)) return;
    final chapterCache = _chapterCache;
    final reviewed = _coverage;
    final download = action == _CacheAction.download;
    final remove = action == _CacheAction.remove;
    final clear = action == _CacheAction.clear;
    if (download && !_eligible) return;
    if (remove && (chapterCache == null || reviewed == null ||
        reviewed.available == 0)) {
      return;
    }
    if (clear && (_bytes ?? 0) == 0) return;
    final generation = ++_generation;
    if (action != _CacheAction.refresh &&
        (!await _confirm(action, reviewed) || !_current(generation))) {
      return;
    }
    _progress.value = (0, 0);
    setState(() {
      _busy = true;
      _downloading = download;
      _cancelling = false;
      _issue = null;
      if (action != _CacheAction.refresh) {
        _retryDownload = false;
        _legacySaved = false;
        _coverage = null;
      }
    });

    SpeechIssue? issue;
    ChapterAudioCoverage? coverage;
    int? bytes;
    var retry = _retryDownload;
    var legacySaved = _legacySaved;
    if (download) {
      try {
        await _cache.download(widget.server!, widget.chapter!.text, (
          done,
          total,
        ) {
          if (_current(generation) && _downloading && !_cancelling) {
            _progress.value = (done, total);
          }
        });
        if (_cancelling) {
          issue = SpeechIssue.cancelled;
        } else if (chapterCache == null) {
          legacySaved = true;
        }
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      }
      if (!_current(generation)) return;
      retry = issue != null;
      setState(() => _downloading = false);
    } else if (remove) {
      try {
        coverage = await chapterCache!.chapter(
          widget.server!,
          widget.chapter!.text,
          review: reviewed!.revision,
        );
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      }
      if (!_current(generation)) return;
    }

    try {
      bytes = await _cache.size(clear: clear);
    } on SynthesisFailure catch (failure) {
      issue ??= failure.issue;
    }
    if (!_current(generation)) return;
    // Inspect even after cancellation, partial failure or a stale removal.
    // The total size cannot tell us whether this voice can replay the chapter.
    if (chapterCache != null && coverage == null) {
      try {
        coverage = await chapterCache.chapter(widget.server!, widget.chapter!.text);
        if (coverage == null && download && issue == null) legacySaved = true;
      } on SynthesisFailure catch (failure) {
        issue ??= failure.issue;
      }
      if (!_current(generation)) return;
    }
    setState(() {
      _bytes = bytes;
      _coverage = coverage;
      _legacySaved = legacySaved && (bytes ?? 0) > 0;
      _retryDownload = retry && coverage?.complete != true;
      _busy = false;
      _issue = issue;
    });
  }

  void _selectPlayback(bool offline) {
    if (!_eligible || !_current(_generation) || _busy || _review != null) return;
    Navigator.pop(context, widget.server!.withOffline(offline));
  }

  Widget _transfer(AppStrings s) => ValueListenableBuilder<(int, int)>(
    valueListenable: _progress,
    builder: (context, progress, _) {
      final (done, total) = progress;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (total > 0) Text(s.downloadActiveProgress(done, total)),
          LinearProgressIndicator(
            value: total == 0 ? null : done / total,
            semanticsLabel: s.listeningDownload,
          ),
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    if (!_current(_generation) || !_downloading) return;
                    setState(() => _cancelling = true);
                    _cache.cancel();
                  },
            child: Text(s.cancel),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final chapter = widget.chapter;
    final server = widget.server;
    final issue = _issue;
    final bytes = _bytes;
    final coverage = _coverage;
    final complete = coverage?.complete ?? _legacySaved;
    final hasClips = (coverage?.available ?? 0) > 0;
    final canRefresh = !_busy && (bytes == null ||
        (_chapterCache != null && coverage == null));
    final theme = Theme.of(context);
    return PopScope<SpeechServer>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _invalidate();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.listeningCache),
          actions: [
            IconButton(
              tooltip: s.refresh,
              onPressed: _busy || !_visible ? null : () => _run(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: !_visible
            ? null
            : SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: Space.sheet,
                      children: [
                        if (chapter == null)
                          Text(s.listeningFromPlayer)
                        else if (!_eligible || server == null)
                          Text(s.listeningUnsupported)
                        else ...[
                          Text(
                            chapter.title,
                            style: theme.textTheme.titleLarge,
                          ),
                          if (server.speaker.isNotEmpty) Text(server.speaker),
                          Text(server.address, textDirection: TextDirection.ltr),
                          const SizedBox(height: Space.md),
                          if (coverage != null)
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                _status(s, coverage),
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: Text(s.listeningOffline),
                            subtitle: Text(s.listeningOfflineHint),
                            value: server.offline,
                            onChanged: _busy ? null : _selectPlayback,
                          ),
                          if (complete)
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.offline_pin_outlined),
                              onPressed: _busy
                                  ? null
                                  : () => _selectPlayback(true),
                              label: Text(s.listeningUseOffline),
                            )
                          else if (!_busy)
                            FilledButton.icon(
                              onPressed: () => _run(_CacheAction.download),
                              icon: Icon(
                                hasClips || _retryDownload
                                    ? Icons.refresh
                                    : Icons.download_rounded,
                              ),
                              label: Text(
                                hasClips
                                    ? s.listeningResumeDownload
                                    : _retryDownload
                                    ? s.retry
                                    : s.listeningDownload,
                              ),
                            ),
                          if (hasClips)
                            TextButton.icon(
                              icon: const Icon(Icons.delete_outline),
                              onPressed: _busy
                                  ? null
                                  : () => _run(_CacheAction.remove),
                              label: Text(s.listeningRemoveChapter),
                            ),
                        ],
                        if (_busy) ...[
                          const SizedBox(height: Space.md),
                          if (_downloading)
                            _transfer(s)
                          else
                            LinearProgressIndicator(semanticsLabel: s.loading),
                        ],
                        if (issue != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              switch (issue) {
                                SpeechIssue.tooLarge => s.listeningLimit,
                                SpeechIssue.stale => s.listeningChapterChanged,
                                _ => issue.message(s),
                              },
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        if (canRefresh)
                          TextButton.icon(
                            onPressed: () => _run(),
                            icon: const Icon(Icons.refresh),
                            label: Text(s.refresh),
                          ),
                        const Divider(height: Space.xl),
                        if (bytes != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              s.listeningTotalCache((bytes / 1024).ceil()),
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ActionTile(
                          icon: Icons.delete_outline,
                          title: s.listeningClear,
                          subtitle: s.listeningClearHint,
                          onTap: _busy || bytes == null || bytes == 0
                              ? null
                              : () => _run(_CacheAction.clear),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
