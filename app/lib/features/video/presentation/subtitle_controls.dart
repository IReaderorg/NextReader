import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../../translation/translation.dart';
import '../domain/offline_media.dart';
import '../domain/subtitles.dart';
import '../video_services.dart';
import 'video_surface.dart';

part 'personal_captions.dart';
part 'subtitle_options.dart';

enum _Problem { local, remote, translation, translationLimit, personal }
enum _CaptionMode { original, translated, bilingual }

/// Per-playback view state. The decoder owns the timed text track and Rust
/// owns document parsing, credentials, translation and provider limits.
class SubtitleControls extends ChangeNotifier {
  SubtitleControls(this._view);

  final VideoControls _view;
  SubtitleTranslationSession? _session;
  List<SubtitleCue> _cues = const [];
  int _revision = 0;
  int _loadId = 0;
  int _displayId = 0;
  int _focused = 0;
  int? _incomingFocus;
  final focused = ValueNotifier<int>(0);
  List<SubtitleCue> get cues => _cues;
  int get delay => _delay;
  bool get transcriptSelected => _sourceIndex == -2;
  int? _sourceIndex;
  String? _alternativeName;
  // An absent provider index alone does not establish that the user picked
  // this track. Only a file pick or our own saved copy can ever be persisted.
  bool _picked = false;
  String? _restored;
  static const _batchSize = 12;
  static const _textBudget = 2 * 1024 * 1024;
  int _completed = 0;
  int _textUnits = 0;
  int? _configuration;
  String? _target;
  final _translated = <int, List<String>>{};
  final _progress = ValueNotifier<int>(0);
  final translationBatch = ValueNotifier<int?>(null);

  String? translationAt(int index) {
    if (!_showTranslation || index < 0 || index >= _cues.length) return null;
    final lines = _translated[index ~/ _batchSize];
    return lines == null ? null : lines[index % _batchSize];
  }

  bool get bilingual => _showTranslation && _bilingual;

  ({bool translated, bool bilingual}) get transcriptLayout =>
      (translated: _showTranslation, bilingual: bilingual);

  ({int start, int end})? get changedCues {
    final batch = translationBatch.value;
    if (batch == null || !_showTranslation) return null;
    final start = batch * _batchSize;
    return (start: start, end: start + (_translated[batch]?.length ?? 0));
  }

  void _forgetTranslation() {
    _target = null;
    _configuration = null;
    _textUnits = _completed = 0;
    _translated.clear();
    _progress.value = 0;
    translationBatch.value = null;
    _showTranslation = _bilingual = false;
  }
  _Problem? _problem;
  bool _visible = false;
  bool _working = false;
  bool _sending = false;
  bool _showTranslation = false;
  bool _bilingual = false;
  bool _disposed = false;
  int _delay = 0;

  bool get visible => _visible && _cues.isNotEmpty;
  bool get _hasTranslation => _completed == _cues.length && _target != null;

  // The downloaded track remains usable across quality switches. Its old
  // index must never be treated as an index in a different rendition.
  void qualityChanged() {
    if (!_sending) {
      ++_loadId;
      _working = false;
      _view.cancelText();
    }
    if (_sourceIndex != null) _sourceIndex = -1;
    notifyListeners();
  }

  void seek(int index) {
    if (_sending && !_disposed) {
      _incomingFocus = index;
      return;
    }
    if (!_disposed && index >= 0 && index < _cues.length) {
      _focused = index;
      focused.value = index;
    }
  }

  void _stop() {
    _session?.close();
    _session = null;
  }

  void reset({bool clear = true}) {
    ++_revision;
    ++_loadId;
    _stop();
    _view.cancelText();
    _cues = const [];
    _incomingFocus = null;
    _focused = _delay = 0;
    _forgetTranslation();
    _sourceIndex = null;
    _alternativeName = null;
    _picked = false;
    _restored = null;
    _problem = null;
    _visible = _working = _sending = false;
    if (clear) unawaited(_view.resetCaptions().catchError((Object _) {}));
    if (!_disposed) {
      focused.value = 0;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    reset(clear: false);
    focused.dispose();
    _progress.dispose();
    translationBatch.dispose();
    super.dispose();
  }

  bool _current(int revision) => !_disposed && revision == _revision;

  Future<void> _display() => _view.display(
    visible: _visible,
    translated: _showTranslation,
    bilingual: _bilingual,
    delay: _delay,
  );

  void previewDelay(double value) {
    _delay = value.round();
    notifyListeners();
  }

  void _update() {
    final request = ++_displayId;
    final revision = _revision;
    notifyListeners();
    unawaited(_display().catchError((Object _) {
      if (!_current(revision) || request != _displayId) return;
      _problem = _Problem.remote;
      notifyListeners();
    }));
  }

  Future<void> _load({
    PlaybackLease? lease,
    int? index,
    List<SubtitleCue>? transcript,
    String? alternativeName,
    Future<List<SubtitleCue>?> Function()? alternative,
    ({PersonalCaptions captions, String revision})? personal,
    bool Function()? allowed,
  }) async {
    if (_working || _disposed || !_view.ready || allowed?.call() == false) return;
    if (alternative == null && index != null && _sourceIndex == index && _cues.isNotEmpty) {
      _problem = null;
      _visible = true;
      _update();
      return;
    }
    final request = ++_loadId;
    bool owns() => !_disposed && request == _loadId;
    bool current() => owns() && allowed?.call() != false;
    _working = true;
    _problem = null;
    notifyListeners();
    try {
      final List<SubtitleCue>? rows;
      var picked = false;
      if (personal != null) {
        rows = personal.captions.cues;
      } else if (alternative != null) {
        rows = await alternative();
      } else if (transcript != null) {
        rows = transcript;
      } else if (index == null) {
        rows = await subtitleReader.pick();
        picked = true;
      } else if (index <= -3) {
        rows = await subtitleReader.embedded(await _view.embedded(-3 - index));
      } else {
        rows = await subtitleReader.source(lease!.address, index);
      }
      if (!current() || rows == null) return;
      if (rows.isEmpty) throw StateError('video.emptyTrack');
      // Selecting a file can be cancelled or return a malformed track. Keep
      // the previous subtitles and any translation running until accepted.
      _sending = true;
      // Do not hand a full-length film's cue list to a WebView in one call.
      for (var start = 0; start < rows.length; start += 96) {
        if (!current()) return;
        final stop = (start + 96).clamp(0, rows.length);
        if (stop == rows.length) {
          // Until the swap, even a failed staging chunk should leave the
          // current track's approved translation running.
          ++_revision;
          _stop();
          _incomingFocus = null;
        }
        await _view.append(
          rows.sublist(start, stop),
          first: start == 0,
          last: stop == rows.length,
        );
        if (stop < rows.length) await Future<void>.delayed(Duration.zero);
      }
      if (!current()) {
        // The last append may have completed while the panel was closing.
        if (owns()) reset();
        return;
      }
      // The decoder swaps only on the last chunk. Keep its previous track,
      // timing and any cached translations usable if staging failed.
      _cues = rows;
      _sourceIndex = index;
      _alternativeName = alternativeName;
      _picked = picked;
      _restored = personal?.revision;
      _visible = true;
      _forgetTranslation();
      _delay = personal?.captions.delayMs ?? 0;
      _focused = (_incomingFocus ?? 0).clamp(0, rows.length - 1);
      focused.value = _focused;
      if (personal != null) {
        await _display();
        if (personal.captions.translated.isNotEmpty && current()) {
          await _restoreTranslation(personal.captions, current);
        }
        if (current()) {
          _focused = (_incomingFocus ?? _focused).clamp(0, rows.length - 1);
          focused.value = _focused;
        } else if (owns()) {
          reset();
        }
      }
    } catch (_) {
      if (current()) {
        _problem = personal != null ? _Problem.personal
            : index == null ? _Problem.local : _Problem.remote;
      }
    } finally {
      if (owns()) {
        _incomingFocus = null;
        _sending = _working = false;
        notifyListeners();
      }
    }
  }

  void _rememberBatch(int batch, List<String> lines, int units) {
    _translated[batch] = List.unmodifiable(lines);
    _textUnits += units;
    _completed += lines.length;
  }

  Future<void> _restoreTranslation(PersonalCaptions saved, bool Function() current) async {
    // Restore only the cache already approved for this file. No translation
    // session, provider settings, or network access are needed to display it.
    final lines = saved.translated;
    if (lines.length != _cues.length || saved.target == null) {
      _problem = _Problem.personal;
      return;
    }
    try {
      for (var start = 0; start < lines.length; start += _batchSize) {
        if (!current()) return;
        final batch = lines.sublist(start, (start + _batchSize).clamp(0, lines.length));
        final units = batch.fold<int>(0, (total, text) => total + text.length);
        if (_textUnits + units > _textBudget) {
          _forgetTranslation();
          _problem = _Problem.translationLimit;
          await _view.clearTranslations().catchError((Object _) {});
          return;
        }
        await _view.translated(start, batch);
        if (!current()) return;
        _rememberBatch(start ~/ _batchSize, batch, units);
        if (_completed % 96 == 0) await Future<void>.delayed(Duration.zero);
      }
      if (!current()) return;
      _target = saved.target;
      _progress.value = _completed;
      _showTranslation = true;
      await _display();
    } catch (_) {
      if (current()) {
        _forgetTranslation();
        _problem = _Problem.personal;
        await _view.clearTranslations().catchError((Object _) {});
      }
    }
  }

  void _disableTranslation() {
    _stop();
    _showTranslation = _bilingual = false;
    _problem = null;
    _update();
  }

  _CaptionMode get _mode => !_showTranslation
      ? _CaptionMode.original
      : _bilingual ? _CaptionMode.bilingual : _CaptionMode.translated;

  void _selectMode(BuildContext context, _CaptionMode mode) {
    if (_working || _disposed || _cues.isEmpty || mode == _mode) return;
    if (mode == _CaptionMode.original) {
      _disableTranslation();
    } else if (_showTranslation) {
      _bilingual = mode == _CaptionMode.bilingual;
      _update();
    } else {
      unawaited(_translate(context, both: mode == _CaptionMode.bilingual));
    }
  }

  Future<void> _translate(
    BuildContext context, {
    bool review = false,
    bool? both,
  }) async {
    if (_disposed || _working || _cues.isEmpty || _session != null) return;
    if (!review && _completed > 0 && _target != null) {
      // Showing previously translated lines is local, even after an
      // interrupted batch. Only an explicit retry can request more.
      _problem = _hasTranslation ? null : _Problem.translation;
      _bilingual = both ?? _bilingual;
      _showTranslation = _visible = true;
      _update();
      return;
    }
    final revision = _revision;
    final track = _loadId;
    final showBoth = both ?? _bilingual;
    final route = ModalRoute.of(context);
    final session = await approveSubtitleTranslation(context);
    if (session == null) return;
    if (!_current(revision) || _working || !_view.ready || !session.active ||
        !context.mounted || _session != null || track != _loadId ||
        route?.isCurrent == false) {
      session.close();
      return;
    }
    _session = session;
    bool ownsTrack() => _current(revision) && identical(_session, session);
    try {
      if (_target != session.target || _configuration != session.revision) {
        if (_translated.isNotEmpty) {
          await _view.clearTranslations();
          if (!ownsTrack()) return;
        }
        _forgetTranslation();
        if (!session.active) return;
      }
      _target = session.target;
      _configuration = session.revision;
      _bilingual = showBoth;
      _showTranslation = _visible = true;
      _problem = null;
      _update();
      // Prefer the scene the user is watching. A seek changes only the
      // next batch and never starts concurrent requests to the provider.
      const size = _batchSize;
      final batches = (_cues.length + size - 1) ~/ size;
      var batch = _focused ~/ size;
      var lastFocus = _focused;
      while (ownsTrack() && session.active && _translated.length < batches) {
        if (lastFocus != _focused) {
          batch = _focused ~/ size;
          lastFocus = _focused;
        }
        while (_translated.containsKey(batch)) {
          batch = (batch + 1) % batches;
        }
        final start = batch * size;
        final stop = (start + size).clamp(0, _cues.length);
        final translated = await session.translate([
          for (var i = start; i < stop; i++) _cues[i].text,
        ]);
        if (!ownsTrack() || !session.active) return;
        if (translated.length != stop - start) {
          throw StateError('video.translation');
        }
        // The transcript and timed display share the same bounded, per-track
        // text. Retry never sends an already accepted batch to the provider.
        final units = translated.fold<int>(0, (total, text) => total + text.length);
        if (_textUnits + units > _textBudget) {
          _problem = _Problem.translationLimit;
          return;
        }
        await _view.translated(start, translated);
        if (!ownsTrack() || !session.active) return;
        _rememberBatch(batch, translated, units);
        _progress.value = _completed;
        translationBatch.value = batch;
        batch = (batch + 1) % batches;
      }
    } catch (_) {
      if (ownsTrack()) _problem = _Problem.translation;
    } finally {
      session.close();
      if (ownsTrack()) {
        _session = null;
        if (!_hasTranslation) {
          if (_completed == 0) _showTranslation = _bilingual = false;
          _problem ??= _Problem.translation;
        }
        _update();
      }
    }
  }
}

class SubtitlePanel extends StatefulWidget {
  const SubtitlePanel({
    super.key,
    required this.controls,
    required this.lease,
    required this.languages,
    this.embedded = const [],
    this.embeddedNames,
    this.showAlternatives = false,
    this.offline = false,
    required this.transcript,
  });

  final SubtitleControls controls;
  final PlaybackLease? lease;
  final List<String> languages;
  final List<String> embedded;
  final Future<List<String>>? embeddedNames;
  final bool showAlternatives;
  final bool offline;
  final List<SubtitleCue> transcript;

  @override
  State<SubtitlePanel> createState() => _SubtitlePanelState();

  Widget _build(
    BuildContext context,
    Widget? alternatives,
    _PersonalSection? personal,
    bool changingFile,
    List<String> embedded,
    ScrollController scroll,
  ) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final state = controls;
    final busy = state._working || changingFile;
    final loaded = state._cues.isNotEmpty;
    final selected = state._sourceIndex;
    final issue = state._problem;
    final chosen = !state.visible ? s.off : state._alternativeName ??
        (state._picked ? s.videoLocalTrack : s.videoOriginalTrack);
    Widget track({
      required IconData icon,
      required String title,
      required bool active,
      required VoidCallback select,
      String? detail,
    }) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: detail == null ? null : Text(detail),
      selected: active,
      trailing: active ? const Icon(Icons.check_rounded) : null,
      enabled: !busy,
      onTap: busy ? null : select,
    );

    return Column(
      children: [
        Padding(
          padding: Space.gutter,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  chosen.isEmpty ? s.videoCaptions : s.videoSubtitleList(chosen),
                  style: theme.textTheme.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: s.done,
                icon: const Icon(Icons.done_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        Expanded(
          child: ListView(
            controller: scroll,
            padding: Space.sheet,
            children: [
              if (issue != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: Space.md),
                    child: Text(
                      switch (issue) {
                        _Problem.local => s.videoCaptionError,
                        _Problem.personal => s.personalCaptionsUnavailable,
                        _Problem.remote => s.videoLoadTrackFailure,
                        _Problem.translation => state._completed == 0
                            ? s.videoTranslateFailed
                            : s.videoTranslatePartial(
                                s.formatNumber(state._completed * 100 ~/ state._cues.length),
                              ),
                        _Problem.translationLimit => s.videoTranslateLimit,
                      },
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ),
              SettingsGroup(
                children: [
                  track(
                    icon: Icons.subtitles_off_outlined,
                    title: s.off,
                    active: !state.visible,
                    select: () {
                      state._visible = false;
                      state._disableTranslation();
                    },
                  ),
                  if (loaded && (selected == null || selected == -1) &&
                      personal?.ownsTrack != true)
                    track(
                      icon: Icons.description_outlined,
                      title: state._alternativeName ??
                          (selected == null ? s.videoLocalTrack : s.videoOriginalTrack),
                      active: state.visible,
                      select: () {
                        state._visible = true;
                        state._update();
                      },
                    ),
                  if (offline && lease != null && languages.isNotEmpty)
                    track(
                      icon: Icons.subtitles_outlined,
                      title: languages.first.isEmpty
                          ? s.offlineCaptionTrack(s.formatNumber(1))
                          : languages.first,
                      detail: s.offlineMediaLocalTrack,
                      active: state.visible && selected == 0,
                      select: () => state._load(
                        lease: lease,
                        index: 0,
                        alternativeName: languages.first.isEmpty
                            ? s.offlineCaptionTrack(s.formatNumber(1))
                            : languages.first,
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.folder_open_rounded),
                    title: Text(s.videoCaptionFile),
                    subtitle: Text(s.videoFileTypes),
                    enabled: !busy,
                    onTap: busy ? null : () => state._load(),
                  ),
                  if (alternatives != null) alternatives,
                ],
              ),
              if (personal != null) ...[
                const SizedBox(height: Space.md),
                personal,
              ],
              if (state.visible) ...[
                const SizedBox(height: Space.lg),
                _translation(context, busy),
                const SizedBox(height: Space.lg),
                _SubtitleTiming(state, enabled: !busy),
              ],
              if (transcript.isNotEmpty || languages.isNotEmpty || embedded.isNotEmpty)
                const SizedBox(height: Space.lg),
              if (transcript.isNotEmpty)
                track(
                  icon: Icons.notes_rounded,
                  title: s.videoTranscript,
                  active: state.visible && state.transcriptSelected,
                  select: () => state._load(
                    index: -2,
                    transcript: transcript,
                    alternativeName: s.videoTranscript,
                  ),
                ),
              if (!offline && lease != null)
                for (final (index, language) in languages.indexed)
                  track(
                    icon: Icons.subtitles_outlined,
                    title: language.isEmpty ? s.offlineCaptionTrack(s.formatNumber(index + 1)) : language,
                    active: state.visible && selected == index,
                    select: () => state._load(
                      lease: lease,
                      index: index,
                      alternativeName: language.isEmpty ? s.offlineCaptionTrack(s.formatNumber(index + 1)) : language,
                    ),
                  ),
              if (embedded.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.md),
                  child: Text(s.videoEmbeddedHint, style: theme.textTheme.bodySmall),
                ),
              for (final (index, label) in embedded.indexed)
                track(
                  icon: Icons.closed_caption_outlined,
                  title: label.isEmpty ? s.offlineCaptionTrack(s.formatNumber(index + 1)) : label,
                  detail: s.videoEmbedded,
                  active: state.visible && selected == -3 - index,
                  select: () => state._load(
                    index: -3 - index,
                    alternativeName: label.isEmpty
                        ? s.offlineCaptionTrack(s.formatNumber(index + 1))
                        : label,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _translation(BuildContext context, bool busy) {
    final s = context.l10n;
    final state = controls;
    final loaded = state._cues.isNotEmpty;
    final running = state._session != null;
    return SettingsGroup(
      children: [
        ValueListenableBuilder<int>(
          valueListenable: state._progress,
          builder: (context, completed, _) {
            final progress = loaded && state._cues.isNotEmpty
                ? completed / state._cues.length
                : 0.0;
            return Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.translate_rounded),
                  title: Text(s.subtitleTranslationTitle),
                  subtitle: Text(
                    !loaded
                        ? s.videoPickFirst
                        : running
                        ? s.videoTranslateProgress(s.formatNumber((progress * 100).floor()))
                        : state._showTranslation && state._target != null
                        ? s.videoLanguageTrack(state._target!)
                        : s.videoOriginalTrack,
                  ),
                ),
                if (running) LinearProgressIndicator(value: progress),
              ],
            );
          },
        ),
        Padding(
          padding: Space.gutter,
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final mode in _CaptionMode.values)
                ChoiceChip(
                  label: Text(switch (mode) {
                    _CaptionMode.original => s.videoOriginalTrack,
                    _CaptionMode.translated => s.translated,
                    _CaptionMode.bilingual => s.videoOriginalAndTranslated,
                  }),
                  selected: state._mode == mode,
                  onSelected: busy || !loaded
                      ? null
                      : (_) => state._selectMode(context, mode),
                ),
            ],
          ),
        ),
        if (!running && loaded &&
            (state._problem == _Problem.translation || state._showTranslation))
          ListTile(
            enabled: !busy,
            leading: Icon(state._problem == _Problem.translation
                ? Icons.refresh_rounded : Icons.tune_rounded),
            title: Text(state._problem == _Problem.translation ? s.retry : s.translationSettingsTitle),
            onTap: busy ? null : () => unawaited(state._translate(context, review: true)),
          ),
      ],
    );
  }
}

class _SubtitleTiming extends StatefulWidget {
  const _SubtitleTiming(this.controls, {required this.enabled});

  final SubtitleControls controls;
  final bool enabled;

  @override
  State<_SubtitleTiming> createState() => _SubtitleTimingState();
}

class _SubtitleTimingState extends State<_SubtitleTiming> {
  int? _preview;

  @override
  void didUpdateWidget(_SubtitleTiming oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || oldWidget.controls != widget.controls) {
      _preview = null;
    }
  }

  void _apply(int value) {
    if (!widget.enabled || widget.controls._working) return;
    setState(() => _preview = null);
    widget.controls._delay = value.clamp(-5000, 5000);
    widget.controls._update();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final delay = _preview ?? widget.controls.delay;
    String label(int value) => s.videoDelayValue(s.formatNumber(value));
    return SettingsGroup(
      children: [
        ListTile(
          title: Text(s.videoSubtitleDelay),
          subtitle: Text(label(delay)),
          trailing: IconButton(
            tooltip: s.reset,
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: !widget.enabled || delay == 0 ? null : () => _apply(0),
          ),
        ),
        Row(
          children: [
            IconButton(
              tooltip: s.videoCaptionsEarlier,
              icon: const Icon(Icons.remove_rounded),
              onPressed: !widget.enabled || delay <= -5000
                  ? null : () => _apply(delay - 100),
            ),
            Expanded(
              child: Slider(
                min: -5000,
                max: 5000,
                divisions: 100,
                value: delay.clamp(-5000, 5000).toDouble(),
                label: label(delay),
                semanticFormatterCallback: (value) => label(value.round()),
                onChanged: widget.enabled
                    ? (value) => setState(() => _preview = value.round())
                    : null,
                onChangeEnd: (value) {
                  if (_preview != null) _apply(value.round());
                },
              ),
            ),
            IconButton(
              tooltip: s.videoCaptionsLater,
              icon: const Icon(Icons.add_rounded),
              onPressed: !widget.enabled || delay >= 5000
                  ? null : () => _apply(delay + 100),
            ),
          ],
        ),
      ],
    );
  }
}
