import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart' show copyText, notify;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/subtitles.dart';
import 'subtitle_controls.dart';

part 'transcript_search.dart';

String playbackTime(AppStrings s, int millis) {
  final seconds = Duration(milliseconds: millis).inSeconds;
  String two(int value) => s.formatNumber(value).padLeft(2, s.formatNumber(0));
  return [
    if (seconds >= 3600) s.formatNumber(seconds ~/ 3600),
    two(seconds ~/ 60 % 60),
    two(seconds % 60),
  ].join(':');
}

class VideoTimelineSheet extends StatefulWidget {
  const VideoTimelineSheet({
    super.key,
    required this.captions,
    required this.timeline,
    required this.seekable,
    this.initialPositionMs,
    this.readPosition,
    this.allowTranscriptFollow = true,
  });

  final SubtitleControls captions;
  final PlaybackTimeline timeline;
  final bool seekable;
  final int? initialPositionMs;
  final Future<int> Function()? readPosition;
  final bool allowTranscriptFollow;

  @override
  State<VideoTimelineSheet> createState() => _VideoTimelineSheetState();
}

// Subscribe once for the viewport. Only rows gaining or losing the
// playhead need to recompute their text, actions and selection style.
class _TranscriptCursor extends InheritedModel<int> {
  const _TranscriptCursor(this.index, {required super.child});

  final int? index;

  @override
  bool updateShouldNotify(_TranscriptCursor oldWidget) =>
      index != oldWidget.index;

  @override
  bool updateShouldNotifyDependent(
    _TranscriptCursor oldWidget,
    Set<int> rows,
  ) => rows.contains(oldWidget.index) || rows.contains(index);
}

class _VideoTimelineSheetState extends State<VideoTimelineSheet>
    with WidgetsBindingObserver {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _paused = ValueNotifier(false);
  final _query = TextEditingController();
  final _field = FocusNode();
  _TranscriptSearch? _find;
  bool _resumeFollow = false;
  bool _deferredFollow = false;
  bool _sampling = false;
  late int _timingTrack;
  String Function(AppStrings)? _timingMessage;
  ({int before, int applied})? _undoTiming;
  int _request = 0;
  late List<SubtitleCue> _rows;
  bool _timed = false;
  final _sample = ValueNotifier<int?>(null);
  Timer? _nextSample;
  Future<int>? _reading;
  bool _providerTimed = false;
  int? _markerPosition;
  int _pivot = 0;
  Key _viewKey = UniqueKey();
  ({int index, BuildContext context})? _line;
  bool _markers = false, _queued = false, _moving = false;
  bool _retired = false;
  SecurityController? _security;
  int? _session;
  bool _boundSecurity = false;
  bool _copyAllowed = false;
  int _copySession = 0;

  SubtitleControls get _captions => widget.captions;
  int? get _current => _timed
      ? _captions.focused.value.clamp(0, _rows.length - 1)
      : _sample.value;
  bool get _canFollowProvider =>
      !_timed &&
      _providerTimed &&
      widget.allowTranscriptFollow &&
      widget.readPosition != null;
  bool get _visible =>
      mounted &&
      !_retired &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.isCurrentOf(context) != false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_timed) setState(() {});
      if (_deferredFollow) _follow();
      return;
    }
    _find?.pause();
    final busy = _sampling;
    _cancelSample();
    _copySession++;
    if (busy || _copyAllowed || _timed) setState(() {});
  }

  void _bind() {
    _captions.addListener(_trackChanged);
    _captions.focused.addListener(_follow);
    _reset();
  }

  void _unbind(SubtitleControls captions) {
    captions.removeListener(_trackChanged);
    captions.focused.removeListener(_follow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final wasAllowed = _copyAllowed;
    _copyAllowed =
        security?.sealed == false &&
        ReadingScope.maybeOf(context)?.incognito == false;
    if (ModalRoute.isCurrentOf(context) == false ||
        _boundSecurity && wasAllowed != _copyAllowed) {
      _find?.pause();
      _copySession++;
      _cancelSample();
    }
    if (!_boundSecurity) {
      _security = security;
      _session = security?.coverSession;
      _boundSecurity = true;
    }
    if (!_retired &&
        (security?.sealed == true ||
            !identical(security, _security) ||
            security?.coverSession != _session)) {
      _retired = true;
      _stopSearch();
    }
    if (_deferredFollow && _visible) _follow();
  }

  @override
  void didUpdateWidget(VideoTimelineSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.captions != _captions) {
      _unbind(oldWidget.captions);
      _bind();
    } else if (!_timed &&
        (!identical(_rows, widget.timeline.transcript) ||
            oldWidget.initialPositionMs != widget.initialPositionMs ||
            oldWidget.readPosition != widget.readPosition ||
            oldWidget.allowTranscriptFollow != widget.allowTranscriptFollow)) {
      _reset();
    } else if (_rows.isNotEmpty && widget.timeline.markers.isEmpty) {
      _markers = false;
    }
    if (!identical(widget.timeline.markers, oldWidget.timeline.markers) ||
        widget.initialPositionMs != oldWidget.initialPositionMs) {
      _markerPosition = widget.initialPositionMs;
      if (_markers) {
        _request++;
        _sampling = false;
        if (_markerPosition == null) _scheduleMarkerSample();
      }
    }
  }

  @override
  void dispose() {
    _nextSample?.cancel();
    _sample.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _unbind(_captions);
    _find?.dispose();
    _field.dispose();
    _query.dispose();
    _scroll.dispose();
    _paused.dispose();
    super.dispose();
  }

  void _trackChanged() {
    if (_retired) return;
    if (_timed != _captions.cues.isNotEmpty ||
        (_timed && !identical(_rows, _captions.cues))) {
      setState(_reset);
    } else {
      if (_timingTrack != _captions.timingTrack ||
          !_sampling &&
              _undoTiming != null &&
              _undoTiming!.applied != _captions.delay) {
        setState(() {
          _timingTrack = _captions.timingTrack;
          _timingMessage = null;
          _undoTiming = null;
          if (!_markers && _timed) {
            _request++;
            _sampling = false;
          }
        });
      }
      _find?.displayChanged();
    }
  }

  int _lineAt(int position) {
    var first = 0, last = _rows.length;
    while (last - first > 1) {
      final middle = (first + last) ~/ 2;
      if (_rows[middle].startMs <= position) {
        first = middle;
      } else {
        last = middle;
      }
    }
    return first;
  }

  void _reset() {
    _copySession++;
    _deferredFollow = false;
    _stopSearch();
    _timingTrack = _captions.timingTrack;
    _timingMessage = null;
    _undoTiming = null;
    _timed = _captions.cues.isNotEmpty;
    _rows = _timed ? _captions.cues : widget.timeline.transcript;
    _markers = _rows.isEmpty;
    _markerPosition = widget.initialPositionMs;
    if (_markers && _markerPosition == null) _scheduleMarkerSample();
    _providerTimed =
        !_timed &&
        widget.allowTranscriptFollow &&
        widget.readPosition != null &&
        _rows.length > 1 &&
        _rows.first.startMs >= 0 &&
        _rows.last.startMs > _rows.first.startMs;
    for (var i = 0; _providerTimed && i < _rows.length; i++) {
      final cue = _rows[i];
      _providerTimed =
          cue.endMs > cue.startMs &&
          (i == 0 || cue.startMs >= _rows[i - 1].startMs);
    }
    final position = widget.initialPositionMs;
    _sample.value =
        !_timed && position != null && position >= 0 && _rows.isNotEmpty
        ? _lineAt(position)
        : null;
    // Opening the sheet takes a snapshot. Only an explicit tap starts reads.
    _paused.value = !_timed;
    _center(_current ?? 0);
  }

  void _anchor() {
    _paused.value = false;
    _center(_current ?? 0);
  }

  void _center(int index) {
    _line = null;
    _pivot = index;
    _viewKey = UniqueKey();
  }

  void _openSearch() {
    if (!_visible || _markers || _rows.isEmpty) return;
    if (_find == null) {
      setState(() {
        _resumeFollow = _timed && !_paused.value;
        _cancelSample();
        _paused.value = true;
        _line = null;
        _find = _TranscriptSearch(
          rows: _rows,
          captions: _timed ? _captions : null,
          origin: _current ?? _pivot,
          onJump: (index) {
            if (!_visible || _markers || _find == null) return;
            _resumeFollow = false;
            setState(() {
              _request++;
              _sampling = false;
              _center(index);
            });
          },
        );
      });
    }
    _field.requestFocus();
  }

  void _cancelSample() {
    _nextSample?.cancel();
    _nextSample = null;
    _request++;
    _sampling = false;
    if (!_timed) _paused.value = true;
  }

  void _stopSearch() {
    _cancelSample();
    _find?.dispose();
    _find = null;
    if (_field.hasFocus) _field.unfocus();
    if (_query.text.isNotEmpty) _query.clear();
  }

  void _closeSearch() => setState(() {
    _stopSearch();
    if (_resumeFollow) _anchor();
  });

  // Marker refresh, follow and cue alignment share a decoder channel.
  Future<void> _waitForPosition() async {
    final pending = _reading;
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // Its owner handles the failure.
    }
  }

  Future<int?> _readPosition(int request) async {
    if (_reading != null) await _waitForPosition();
    if (request != _request || !_visible) return null;
    final read = widget.readPosition;
    if (read == null) return null;
    final result = _reading = read();
    try {
      final position = await result;
      if (request != _request || !_visible) return null;
      if (position < 0 || position > 0xffffffff) throw const FormatException();
      return position;
    } finally {
      if (identical(_reading, result)) _reading = null;
    }
  }

  void _scheduleFollow(int last, {bool stationary = false}) {
    final request = _request;
    bool current() =>
        request == _request &&
        _visible &&
        _canFollowProvider &&
        !_markers &&
        !_paused.value &&
        _find == null;
    if (!current()) return;
    _nextSample = Timer(const Duration(seconds: 1), () async {
      if (!current()) return;
      try {
        final position = await _readPosition(request);
        if (position == null || !current()) return;
        // There is no playing flag on the position port. Stop sampling a
        // stationary decoder, including paused and completed playback.
        if (position == last && stationary) {
          _cancelSample();
          return;
        }
        final index = _lineAt(position);
        if (index != _sample.value) {
          _sample.value = index;
          _follow();
        }
        _scheduleFollow(position, stationary: position == last);
      } catch (_) {
        if (!mounted || !current()) return;
        _cancelSample();
        notify(context, context.l10n.videoPositionUnavailable);
      }
    });
  }

  Future<void> _jumpToCurrent() async {
    if (!_visible || _sampling || _markers || _rows.isEmpty) return;
    _find?.pause();
    int? start;
    if (!_timed && widget.readPosition != null) {
      final request = ++_request;
      setState(() => _sampling = true);
      try {
        start = await _readPosition(request);
        if (start == null || !mounted || request != _request || !_visible) {
          return;
        }
        _sample.value = _lineAt(start);
      } catch (_) {
        if (mounted && request == _request && _visible) {
          setState(() => _sampling = false);
          notify(context, context.l10n.videoPositionUnavailable);
        }
        return;
      }
    }
    setState(() {
      _stopSearch();
      _anchor();
    });
    if (start != null && _canFollowProvider) _scheduleFollow(start);
  }

  void _pause() {
    if (_moving) return;
    if (_find != null) {
      _resumeFollow = false;
      _find!.pause();
    }
    if (!_timed && !_markers && _sampling) setState(_cancelSample);
    if (_paused.value || _current == null) return;
    _line = null;
    if (!_timed) _cancelSample();
    _paused.value = true;
  }

  void _follow() {
    _deferredFollow = false;
    if (_retired ||
        _queued ||
        _paused.value ||
        _markers ||
        !_timed && !_canFollowProvider) {
      return;
    }
    // While covered, keep just the latest native cue. Do not wake layout
    // or move the hidden scroll position for every caption.
    if (!_visible) {
      _deferredFollow = _timed;
      return;
    }
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted ||
          _retired ||
          _paused.value ||
          _markers ||
          !_timed && !_canFollowProvider) {
        return;
      }
      if (!_visible) {
        _deferredFollow = _timed;
        return;
      }
      // Rapid scrubbing may return to the same cue within a frame. Its
      // mounted row is still valid even when no rebuild was necessary.
      final line = _line?.index == _current ? _line?.context : null;
      final box = line != null && line.mounted ? line.findRenderObject() : null;
      if (box is! RenderBox || !box.attached || !box.hasSize) {
        // A seek beyond the lazy cache starts a fresh viewport at that cue.
        setState(_anchor);
        return;
      }
      if (!_scroll.hasClients) return;
      final position = _scroll.position;
      _moving = true;
      try {
        // A zero-duration move leaves no animation competing with a drag.
        unawaited(
          position.ensureVisible(
            box,
            alignment: box.size.height > position.viewportDimension ? 0 : .4,
            duration: Duration.zero,
          ),
        );
      } finally {
        _moving = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String _name(AppStrings s, String kind) => switch (kind) {
    'intro' => s.videoIntro,
    'outro' => s.videoOutro,
    'recap' => s.videoRecap,
    'preview' => s.videoPreview,
    'ad' => s.videoAd,
    'highlight' => s.videoHighlight,
    _ => s.videoChapter,
  };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_retired) {
      return ListTile(
        title: Text(s.videoLocked),
        trailing: IconButton(
          tooltip: s.close,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.pop(context),
        ),
      );
    }
    final find = _markers ? null : _find;
    return PopScope<int>(
      canPop: find == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _cancelSample();
        } else if (find != null) {
          _closeSearch();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          if (!_markers && _rows.isNotEmpty) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _openSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _openSearch,
          },
          if (find != null) ...{
            const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
            const SingleActivator(LogicalKeyboardKey.f3): () => find.move(1),
            const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
                find.move(-1),
          },
        },
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: LayoutBuilder(
            builder: (context, box) => Column(
              children: [
                // Landscape keyboards can leave less room than a toolbar.
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * .74),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: EdgeInsets.symmetric(
                      horizontal: box.maxWidth < 360 ? Space.xs : Space.md,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (find == null)
                          _heading(s)
                        else
                          _searchHeader(s, find),
                        if (!_markers && _timed && _sampling)
                          LinearProgressIndicator(
                            semanticsLabel: s.videoSubtitleDelay,
                          )
                        else if (!_markers && _timingMessage != null)
                          _timingStatus(s),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: IndexedStack(
                    sizing: StackFit.expand,
                    index: _markers ? 1 : 0,
                    children: [
                      ExcludeFocus(
                        excluding: _markers,
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListenableBuilder(
                            listenable: _timed && !_markers && _visible
                                ? _captions.focused
                                : _sample,
                            builder: (_, child) => _TranscriptCursor(
                              _markers || _rows.isEmpty ? null : _current,
                              child: child!,
                            ),
                            child: _transcript(),
                          ),
                        ),
                      ),
                      ExcludeFocus(
                        excluding: !_markers,
                        child: Material(
                          type: MaterialType.transparency,
                          child: _chapters(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool get _hasMarkers =>
      widget.timeline.markers.isNotEmpty && _rows.isNotEmpty;
  bool get _canJump => _current != null || widget.readPosition != null;

  void _scheduleMarkerSample() {
    final request = _request;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && request == _request && _markers) {
        unawaited(_sampleMarker());
      }
    });
  }

  Future<void> _sampleMarker() async {
    if (!_visible ||
        !_markers ||
        _sampling ||
        widget.readPosition == null ||
        widget.timeline.markers.isEmpty) {
      return;
    }
    final request = ++_request;
    setState(() => _sampling = true);
    try {
      final position = await _readPosition(request);
      if (position != null &&
          mounted &&
          _visible &&
          request == _request &&
          _markers) {
        setState(() => _markerPosition = position);
      }
    } catch (_) {
      if (mounted && _visible && request == _request) {
        notify(context, context.l10n.videoPositionUnavailable);
      }
    } finally {
      if (mounted && request == _request) setState(() => _sampling = false);
    }
  }

  void _seekMarker(int position) {
    if (!_visible || !_markers || !widget.seekable || position < 0) {
      return;
    }
    Navigator.pop(context, position);
  }

  Widget _markerButton(AppStrings s) => IconButton(
    tooltip: _markers ? s.videoTranscript : s.videoShowMarkers,
    icon: Icon(_markers ? Icons.notes_rounded : Icons.flag_outlined),
    onPressed: () {
      _field.unfocus();
      setState(() {
        _cancelSample();
        _copySession++;
        _markers = !_markers;
      });
      if (_markers) {
        unawaited(_sampleMarker());
      } else {
        _follow();
      }
    },
  );

  Widget _currentButton(AppStrings s) => ValueListenableBuilder<bool>(
    valueListenable: _paused,
    builder: (context, paused, _) {
      final following = (_timed || _canFollowProvider) && !paused;
      return IconButton.filledTonal(
        tooltip: following
            ? s.listeningPauseLineFollow
            : _canFollowProvider
            ? s.videoFollowCue
            : s.videoJumpToCue,
        isSelected: following,
        selectedIcon: const Icon(Icons.gps_fixed_rounded),
        icon: const Icon(Icons.gps_not_fixed_rounded),
        onPressed: _sampling
            ? null
            : following
            ? _pause
            : _jumpToCurrent,
      );
    },
  );

  Widget _heading(AppStrings s) => Row(
    children: [
      Expanded(
        child: Text(
          _markers ? s.videoChapters : s.videoTranscript,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
      if (!_markers && _rows.isNotEmpty)
        IconButton(
          tooltip: s.videoFindCue,
          icon: const Icon(Icons.search_rounded),
          onPressed: _openSearch,
        ),
      if (!_markers && _canJump) _currentButton(s),
      if (_markers && widget.readPosition != null)
        IconButton(
          tooltip: s.refresh,
          icon: const Icon(Icons.refresh_rounded),
          onPressed: _sampling ? null : _sampleMarker,
        ),
      if (_hasMarkers) _markerButton(s),
      IconButton(
        tooltip: s.close,
        icon: const Icon(Icons.close_rounded),
        onPressed: () => Navigator.pop(context),
      ),
    ],
  );

  Widget _searchHeader(AppStrings s, _TranscriptSearch find) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          BackButton(onPressed: _closeSearch),
          Expanded(
            child: TextField(
              controller: _query,
              focusNode: _field,
              maxLength: 256,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.search,
              onChanged: (value) {
                if (_sampling) {
                  setState(() {
                    _request++;
                    _sampling = false;
                  });
                }
                find.change(value);
              },
              onSubmitted: (_) => find.move(0),
              decoration: InputDecoration(
                hintText: s.videoFindCue,
                counterText: '',
                isDense: true,
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _query,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: s.clearSearch,
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _query.clear();
                            find.change('');
                            _field.requestFocus();
                          },
                        ),
                ),
              ),
            ),
          ),
          if (_hasMarkers) _markerButton(s),
        ],
      ),
      ListenableBuilder(
        listenable: find,
        builder: (context, _) {
          final count = find.total;
          final label = find.empty
              ? s.videoTranscript
              : count == 0
              ? s.noMatchesFound
              : s.videoMatchCount(find.position, count);
          return Row(
            children: [
              const SizedBox(width: Space.sm),
              Expanded(
                child: find.busy
                    ? const LinearProgressIndicator()
                    : Semantics(
                        liveRegion: !find.empty,
                        child: Text(
                          label,
                          style: Theme.of(context).textTheme.labelLarge,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
              ),
              IconButton(
                tooltip: s.videoPreviousMatch,
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
                onPressed: count == 0 ? null : () => find.move(-1),
              ),
              IconButton(
                tooltip: s.videoNextMatch,
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                onPressed: count == 0 ? null : () => find.move(1),
              ),
              if (_canJump) _currentButton(s),
            ],
          );
        },
      ),
    ],
  );

  Widget _chapters() => ListView.builder(
    primary: false,
    padding: Space.sheet,
    itemCount: widget.timeline.markers.length + 1,
    itemBuilder: (context, index) {
      final s = context.l10n;
      final position = _markerPosition;
      if (index == 0) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (position != null)
              Text('${s.playerPosition} · ${playbackTime(s, position)}'),
            if (!widget.seekable) Text(s.videoNoSeek),
            if (_sampling) const LinearProgressIndicator(),
          ],
        );
      }
      final markers = widget.timeline.markers;
      final marker = markers[index - 1];
      final span = marker.endMs > marker.startMs;
      final active =
          position != null &&
          position >= marker.startMs &&
          (span
              ? position < marker.endMs
              : index == markers.length || position < markers[index].startMs);
      final start = playbackTime(s, marker.startMs);
      final end = playbackTime(s, marker.endMs);
      return ListTile(
        selected: active,
        leading: active
            ? Icon(Icons.play_arrow_rounded, semanticLabel: s.videoNowPlaying)
            : null,
        title: Text(_name(s, marker.kind)),
        subtitle: Text(
          span ? '$start – $end' : start,
          textDirection: TextDirection.ltr,
        ),
        onTap: widget.seekable ? () => _seekMarker(marker.startMs) : null,
        trailing: widget.seekable && span
            ? IconButton(
                onPressed: () => _seekMarker(marker.endMs),
                tooltip: '${s.videoSkipSection} · $end',
                icon: const Icon(Icons.skip_next_rounded),
              )
            : null,
      );
    },
  );

  Widget _transcript() {
    if (_rows.isEmpty) return const SizedBox.shrink();
    const center = ValueKey('playing-line');
    // Both halves grow away from the opening cue. Variable-height original
    // and translated lines require no height estimates or offscreen layout.
    return Padding(
      padding: Space.sheet,
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (focused) _pause();
        },
        child: NotificationListener<ScrollStartNotification>(
          onNotification: (event) {
            if (event.depth == 0) _pause();
            return false;
          },
          child: CustomScrollView(
            key: _viewKey,
            controller: _scroll,
            center: center,
            anchor: _pivot == 0 ? 0 : .35,
            semanticChildCount: _rows.length,
            slivers: [
              if (_pivot > 0)
                SliverList.builder(
                  itemCount: _pivot,
                  addSemanticIndexes: false,
                  itemBuilder: (_, i) => _cue(_pivot - 1 - i),
                ),
              SliverList.builder(
                key: center,
                itemCount: _rows.length - _pivot,
                addSemanticIndexes: false,
                itemBuilder: (_, i) => _cue(_pivot + i),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _cueAvailable(List<SubtitleCue> rows) =>
      _visible && !_markers && identical(rows, _rows);

  Widget _timingStatus(AppStrings s) => Row(
    children: [
      Expanded(
        child: Semantics(liveRegion: true, child: Text(_timingMessage!(s))),
      ),
      if (_undoTiming != null && _undoTiming!.applied == _captions.delay)
        IconButton(
          tooltip: s.undo,
          icon: const Icon(Icons.undo_rounded),
          onPressed: () => _align(_rows),
        )
      else
        IconButton(
          tooltip: s.close,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => setState(() => _timingMessage = null),
        ),
    ],
  );

  // Only an explicit cue action samples the decoder. Undo restores the
  // previous millisecond delay without sampling or moving playback.
  Future<void> _align(
    List<SubtitleCue> rows, {
    int? index,
    bool match = false,
  }) async {
    final captions = _captions;
    final undo = _undoTiming;
    final before = captions.delay;
    bool available() =>
        _cueAvailable(rows) &&
        _timed &&
        identical(captions, _captions) &&
        captions.canAdjustTiming &&
        (!match || index != null && _find?.canActOn(index) == true);
    if (_sampling ||
        !available() ||
        index == null && (undo == null || undo.applied != before)) {
      return;
    }
    final request = ++_request;
    setState(() => _sampling = true);
    String Function(AppStrings)? message;
    try {
      if (_reading != null && index != null) {
        await _waitForPosition();
        if (!mounted ||
            request != _request ||
            !available() ||
            before != captions.delay) {
          return;
        }
      }
      final delay = index == null
          ? undo!.before
          : await captions.alignmentDelay(index);
      if (!mounted ||
          request != _request ||
          !available() ||
          before != captions.delay) {
        return;
      }
      if (delay == null) {
        message = (s) => s.videoPositionUnavailable;
      } else if (delay.abs() > SubtitleControls.maxDelay) {
        message = (s) => s.listeningAlignmentRange;
      } else if (!await captions.applyDelay(delay)) {
        message = (s) => s.listeningAlignmentFailed;
      } else if (mounted &&
          request == _request &&
          available() &&
          captions.delay == delay) {
        if (before != delay) {
          _undoTiming = index == null ? null : (before: before, applied: delay);
        }
        message = (s) => s.readerOptionValue(
          s.videoSubtitleDelay,
          s.videoDelayValue(s.formatNumber(delay)),
        );
      }
    } catch (_) {
      message = (s) => s.videoPositionUnavailable;
    } finally {
      if (mounted && request == _request) {
        setState(() {
          _sampling = false;
          if (available()) _timingMessage = message;
        });
      }
    }
  }

  void _seekCue(List<SubtitleCue> rows, int index, {required bool match}) {
    if (!widget.seekable ||
        !_cueAvailable(rows) ||
        match && _find?.canActOn(index) != true) {
      return;
    }
    _request++;
    final captions = _timed ? _captions : null;
    final adjusted = rows[index].startMs + (captions?.delay ?? 0);
    captions?.seek(index);
    Navigator.pop(context, adjusted < 0 ? 0 : adjusted);
  }

  Widget _lineActions(
    BuildContext row,
    int index,
    ({String? original, String? translation}) shown, {
    required bool match,
    bool align = false,
  }) {
    final s = row.l10n;
    final rows = _rows;
    final cue = rows[index];
    final captions = _captions;
    final track = captions.timingTrack;
    final revision = captions.translationRevision;
    final layout = captions.transcriptLayout;
    final session = _copySession;
    final privacy = _security?.artRevision;
    final find = _find;
    final search = find?._revision;
    final both = shown.original != null && shown.translation != null;

    // Validate the exact visible line again when a menu choice is invoked.
    // Other batches may arrive without changing this line or its selection.
    bool current() =>
        row.mounted &&
        _visible &&
        _cueAvailable(rows) &&
        session == _copySession &&
        identical(captions, _captions) &&
        privacy == _security?.artRevision &&
        search == _find?._revision &&
        track == captions.timingTrack &&
        identical(find, _find) &&
        (match ? find?.canActOn(index) == true : find == null) &&
        index < rows.length &&
        rows[index] == cue &&
        (!_timed || captions.visible && identical(captions.cues, rows)) &&
        revision == captions.translationRevision &&
        layout == captions.transcriptLayout &&
        shown == _shownCue(rows, index, _timed ? captions : null);
    void copy({bool original = true, bool translation = true}) {
      if (!current() ||
          !_copyAllowed ||
          ReadingScope.maybeOf(context)?.incognito != false) {
        return;
      }
      final text = [
        if (original && shown.original != null) shown.original!,
        if (translation && shown.translation != null) shown.translation!,
      ].join('\n');
      if (text.isNotEmpty) unawaited(copyText(context, text));
    }

    Widget button(VoidCallback press) => match
        ? TextButton.icon(
            onPressed: press,
            icon: const Icon(Icons.copy_rounded),
            label: Text(s.copy),
          )
        : IconButton(
            tooltip: align ? s.listeningLineActions : s.copy,
            icon: Icon(align ? Icons.more_vert : Icons.copy_rounded),
            onPressed: press,
          );
    if (!both && !align) return button(copy);
    return MenuAnchor(
      key: ValueKey((
        session,
        privacy,
        search,
        track,
        revision,
        layout,
        index,
        shown.translation != null,
        both,
        align,
      )),
      consumeOutsideTap: true,
      menuChildren: [
        if (both) ...[
          MenuItemButton(
            onPressed: () => copy(translation: false),
            child: Text(s.listeningCopyOriginal),
          ),
          MenuItemButton(
            onPressed: () => copy(original: false),
            child: Text(s.listeningCopyTranslation),
          ),
        ],
        MenuItemButton(
          leadingIcon: const Icon(Icons.copy_rounded),
          onPressed: copy,
          child: Text(both ? s.listeningCopyBoth : s.copy),
        ),
        if (align)
          MenuItemButton(
            leadingIcon: const Icon(Icons.av_timer_rounded),
            onPressed: _sampling
                ? null
                : () {
                    if (current()) unawaited(_align(rows, index: index));
                  },
            child: Text(s.listeningAlignCue),
          ),
      ],
      builder: (_, menu, _) =>
          button(() => menu.isOpen ? menu.close() : menu.open()),
    );
  }

  Widget _cue(int index) {
    final rows = _rows;
    final captions = _timed ? _captions : null;
    final hit = _find?.selected;
    // Keep the mounted tile when a translation arrives for a different group.
    Widget? tile;
    ({
      bool active,
      bool match,
      int? align,
      int delay,
      bool bilingual,
      String? translation,
      int? copySession,
      int track,
      int revision,
      bool translated,
      AppStrings labels,
      ThemeData theme,
    })?
    previous;
    return IndexedSemantics(
      index: index,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          if (captions != null) ...[captions, captions.translationBatch],
          ?hit,
        ]),
        builder: (context, _) {
          if (!identical(rows, _rows) || _retired) {
            return const SizedBox.shrink();
          }
          final s = context.l10n;
          final theme = Theme.of(context);
          final active =
              InheritedModel.inheritFrom<_TranscriptCursor>(
                context,
                aspect: index,
              )!.index ==
              index;
          final match = hit?.value == index;
          if (active && !_paused.value) {
            _line = (index: index, context: context);
          }
          final text = _shownCue(rows, index, captions);
          final delay = captions?.delay ?? 0;
          final display = (
            active: active,
            match: match,
            copySession:
                _copyAllowed &&
                    (captions == null || captions.visible) &&
                    (hit == null || match)
                ? _copySession
                : null,
            track: _captions.timingTrack,
            revision: _captions.translationRevision,
            translated: _captions.transcriptLayout.translated,
            align:
                captions?.canAlignCue(index) == true && (hit == null || match)
                ? _timingTrack
                : null,
            delay: delay,
            bilingual: captions?.bilingual == true,
            translation: text.translation,
            labels: s,
            theme: theme,
          );
          if (tile != null && display == previous) return tile!;
          previous = display;
          final adjusted = rows[index].startMs + delay;
          final time = adjusted < 0 ? 0 : adjusted;
          final colors = theme.colorScheme;
          final foreground = match
              ? colors.onTertiaryContainer
              : active
              ? colors.onSecondaryContainer
              : colors.primary;
          tile = ListTile(
            selected: active || match,
            selectedTileColor: match
                ? colors.tertiaryContainer
                : colors.secondaryContainer,
            selectedColor: foreground,
            shape: const RoundedRectangleBorder(borderRadius: Space.control),
            trailing: !match && display.copySession != null
                ? _lineActions(
                    context,
                    index,
                    text,
                    match: false,
                    align: display.align != null,
                  )
                : display.align != null
                ? IconButton(
                    tooltip: s.listeningAlignCue,
                    icon: const Icon(Icons.av_timer_rounded),
                    onPressed: _sampling
                        ? null
                        : () {
                            if (display.align == _timingTrack) {
                              unawaited(
                                _align(rows, index: index, match: match),
                              );
                            }
                          },
                  )
                : null,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: Space.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (match)
                      Icon(
                        Icons.search_rounded,
                        color: foreground,
                        size: 18,
                        semanticLabel: s.videoFindCue,
                      ),
                    if (active && hit != null)
                      Icon(
                        Icons.graphic_eq_rounded,
                        color: foreground,
                        size: 18,
                      ),
                    Text(
                      playbackTime(s, time),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: foreground,
                      ),
                      textDirection: TextDirection.ltr,
                    ),
                  ],
                ),
                if (text.original case final original?) Text(original),
                if (text.translation case final translation?) ...[
                  if (text.original != null) const SizedBox(height: Space.xs),
                  Text(translation),
                ],
                if (match)
                  Wrap(
                    spacing: Space.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (widget.seekable)
                        TextButton.icon(
                          onPressed: () => _seekCue(rows, index, match: true),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(s.videoSeekHere),
                        )
                      else
                        Text(s.videoNoSeek, style: theme.textTheme.labelSmall),
                      if (display.copySession != null)
                        _lineActions(context, index, text, match: true),
                    ],
                  ),
              ],
            ),
            onTap: widget.seekable && !match
                ? () => _seekCue(rows, index, match: false)
                : null,
          );
          return tile!;
        },
      ),
    );
  }
}
