import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../sources/domain/source_video.dart';
import '../../translation/translation.dart';
import '../domain/subtitles.dart';
import '../video_services.dart';
import 'video_surface.dart';

enum _Problem { local, remote, translation }

/// Per-playback view state. The decoder owns the timed text track and Rust
/// owns document parsing, credentials, translation and provider limits.
class SubtitleControls extends ChangeNotifier {
  SubtitleControls(this._view);

  final VideoControls _view;
  SubtitleTranslationSession? _session;
  List<SubtitleCue> _cues = const [];
  int _revision = 0;
  int _focused = 0;
  final focused = ValueNotifier<int>(0);
  List<SubtitleCue> get cues => _cues;
  int get delay => _delay;
  bool get transcriptSelected => _sourceIndex == -2;
  int? _sourceIndex;
  int _completed = 0;
  String? _target;
  _Problem? _problem;
  bool _visible = false;
  bool _working = false;
  bool _showTranslation = false;
  bool _bilingual = false;
  bool _disposed = false;
  int _delay = 0;

  bool get visible => _visible && _cues.isNotEmpty;
  bool get _hasTranslation => _completed == _cues.length && _target != null;

  // The downloaded track remains usable across quality switches. Its old
  // index must never be treated as an index in a different rendition.
  void qualityChanged() {
    if (_sourceIndex == null || transcriptSelected) return;
    _sourceIndex = -1;
    notifyListeners();
  }

  void seek(int index) {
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
    _stop();
    _view.cancelText();
    _cues = const [];
    _focused = _completed = _delay = 0;
    _target = null;
    _sourceIndex = null;
    _problem = null;
    _visible = _working = _showTranslation = _bilingual = false;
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
    notifyListeners();
    unawaited(_display().catchError((Object _) {
      if (_disposed) return;
      _problem = _Problem.remote;
      notifyListeners();
    }));
  }

  Future<void> _load({
    PlaybackLease? lease,
    int? index,
    List<SubtitleCue>? transcript,
  }) async {
    if (_working || _disposed || !_view.ready) return;
    if (index != null && _sourceIndex == index && _cues.isNotEmpty) {
      _visible = true;
      _update();
      return;
    }
    final revision = ++_revision;
    _stop();
    _working = true;
    _problem = null;
    notifyListeners();
    try {
      final rows = transcript ?? (index == null
          ? await subtitleReader.pick()
          : index <= -3
          ? await subtitleReader.embedded(await _view.embedded(-3 - index))
          : await subtitleReader.source(lease!.address, index));
      if (!_current(revision) || rows == null) return;
      await _view.resetCaptions();
      if (!_current(revision)) return;
      _cues = rows;
      _sourceIndex = index;
      _visible = true;
      _target = null;
      _showTranslation = _bilingual = false;
      _delay = _completed = _focused = 0;
      focused.value = 0;
      // Do not hand a full-length film's cue list to a WebView in one call.
      for (var start = 0; start < rows.length; start += 96) {
        if (!_current(revision)) return;
        final stop = (start + 96).clamp(0, rows.length);
        await _view.append(rows.sublist(start, stop));
        if (stop < rows.length) await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      if (_current(revision)) {
        _problem = index == null ? _Problem.local : _Problem.remote;
      }
    } finally {
      if (_current(revision)) {
        _working = false;
        notifyListeners();
      }
    }
  }

  void _disableTranslation() {
    _stop();
    _showTranslation = _bilingual = false;
    _problem = null;
    _update();
  }

  Future<void> _translate(BuildContext context) async {
    if (_disposed || _working || _cues.isEmpty || _session != null) return;
    if (_hasTranslation) {
      _showTranslation = _visible = true;
      _update();
      return;
    }
    final revision = _revision;
    final session = await approveSubtitleTranslation(context);
    if (session == null) return;
    if (!_current(revision) || !_view.ready || !session.active ||
        !context.mounted || _session != null) {
      session.close();
      return;
    }
    _session = session;
    _target = session.target;
    _completed = 0;
    _showTranslation = _visible = true;
    _problem = null;
    _update();
    bool ownsTrack() => _current(revision) && identical(_session, session);
    try {
      // Prefer the scene the user is watching. A seek changes only the
      // next batch and never starts concurrent requests to the provider.
      const size = 12;
      final batches = (_cues.length + size - 1) ~/ size;
      final finished = <int>{};
      var batch = _focused ~/ size;
      var lastFocus = _focused;
      while (ownsTrack() && session.active && finished.length < batches) {
        if (lastFocus != _focused) {
          batch = _focused ~/ size;
          lastFocus = _focused;
        }
        while (finished.contains(batch)) {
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
        await _view.translated(start, translated);
        if (!ownsTrack()) return;
        _completed += translated.length;
        finished.add(batch);
        batch = (batch + 1) % batches;
        notifyListeners();
      }
    } catch (_) {
      if (ownsTrack()) _problem = _Problem.translation;
    } finally {
      session.close();
      if (ownsTrack()) {
        _session = null;
        if (!_hasTranslation) {
          _showTranslation = _bilingual = false;
          _problem = _Problem.translation;
        }
        _update();
      }
    }
  }
}

class SubtitlePanel extends StatelessWidget {
  const SubtitlePanel({
    super.key,
    required this.controls,
    required this.lease,
    required this.languages,
    this.embedded = const [],
    required this.transcript,
  });

  final SubtitleControls controls;
  final PlaybackLease? lease;
  final List<String> languages;
  final List<String> embedded;
  final List<SubtitleCue> transcript;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controls,
    builder: _build,
  );

  Widget _build(BuildContext context, Widget? _) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final state = controls;
    final busy = state._working;
    final loaded = state._cues.isNotEmpty;
    final running = state._session != null;
    final selected = state._sourceIndex;
    final progress = loaded ? state._completed / state._cues.length : 0.0;
    final issue = state._problem;
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(s.videoCaptions, style: theme.textTheme.titleLarge),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.done),
            ),
          ],
        ),
        const SizedBox(height: Space.md),
        if (busy) const LinearProgressIndicator(),
        if (embedded.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: Text(s.videoEmbeddedHint, style: theme.textTheme.bodySmall),
          ),
        if (issue != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: Text(
              switch (issue) {
                _Problem.local => s.videoCaptionError,
                _Problem.remote => s.videoLoadTrackFailure,
                _Problem.translation => s.videoTranslateFailed,
              },
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.subtitles_off_outlined),
              title: Text(s.off),
              selected: !state.visible,
              trailing: !state.visible ? const Icon(Icons.check_rounded) : null,
              onTap: busy ? null : () {
                state._visible = false;
                state._disableTranslation();
              },
            ),
            if (transcript.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.notes_rounded),
                title: Text(s.videoTranscript),
                selected: state.visible && state.transcriptSelected,
                trailing: state.visible && state.transcriptSelected
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: busy ? null : () =>
                    state._load(index: -2, transcript: transcript),
              ),
            for (final (index, label) in embedded.indexed)
              ListTile(
                leading: const Icon(Icons.closed_caption_outlined),
                title: Text(label.isEmpty
                    ? s.videoLanguageTrack(s.formatNumber(index + 1))
                    : label),
                subtitle: Text(s.videoEmbedded),
                selected: state.visible && selected == -3 - index,
                trailing: state.visible && selected == -3 - index
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: busy ? null : () => state._load(index: -3 - index),
              ),
            if (lease != null)
              for (final (index, language) in languages.indexed)
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(language),
                  selected: state.visible && selected == index,
                  trailing: state.visible && selected == index
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: busy ? null : () => state._load(lease: lease, index: index),
                ),
            if (loaded && (selected == null || selected == -1))
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(selected == null ? s.videoLocalTrack : s.videoOriginalTrack),
                selected: state.visible,
                trailing: state.visible ? const Icon(Icons.check_rounded) : null,
                onTap: busy ? null : () {
                  state._visible = true;
                  state._update();
                },
              ),
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: Text(s.videoCaptionFile),
              subtitle: Text(s.videoFileTypes),
              onTap: busy ? null : () => state._load(),
            ),
          ],
        ),
        const SizedBox(height: Space.lg),
        SettingsGroup(
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.translate_rounded),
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
              value: state._showTranslation,
              onChanged: busy || !loaded
                  ? null
                  : (enabled) {
                      if (enabled) {
                        unawaited(state._translate(context));
                      } else {
                        state._disableTranslation();
                      }
                    },
            ),
            if (running) LinearProgressIndicator(value: progress),
            if (state._showTranslation)
              SwitchListTile(
                title: Text(s.videoOriginalAndTranslated),
                value: state._bilingual,
                onChanged: (value) {
                  state._bilingual = value;
                  state._update();
                },
              ),
          ],
        ),
        if (state.visible) ...[
          const SizedBox(height: Space.lg),
          SettingsGroup(
            children: [
              ListTile(
                title: Text(s.videoSubtitleDelay),
                subtitle: Text(s.videoDelayValue(s.formatNumber(state._delay))),
                trailing: IconButton(
                  tooltip: s.reset,
                  icon: const Icon(Icons.restart_alt_rounded),
                  onPressed: state._delay == 0 ? null : () {
                    state._delay = 0;
                    state._update();
                  },
                ),
              ),
              Slider(
                min: -5000,
                max: 5000,
                divisions: 100,
                value: state._delay.toDouble(),
                semanticFormatterCallback: (value) =>
                    s.videoDelayValue(s.formatNumber(value.round())),
                onChanged: state.previewDelay,
                onChangeEnd: (_) => state._update(),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
