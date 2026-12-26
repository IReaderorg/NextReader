import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/subtitles.dart';
import 'subtitle_controls.dart';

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
  });

  final SubtitleControls captions;
  final PlaybackTimeline timeline;
  final bool seekable;
  final int? initialPositionMs;

  @override
  State<VideoTimelineSheet> createState() => _VideoTimelineSheetState();
}

class _VideoTimelineSheetState extends State<VideoTimelineSheet> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _paused = ValueNotifier(false);
  late List<SubtitleCue> _rows;
  late bool _timed;
  int? _sample;
  int _pivot = 0;
  Key _viewKey = UniqueKey();
  BuildContext? _line;
  bool _markers = false, _queued = false, _moving = false;
  bool _retired = false;

  SubtitleControls get _captions => widget.captions;
  int? get _current => _timed
      ? _captions.focused.value.clamp(0, _rows.length - 1)
      : _sample;

  @override
  void initState() {
    super.initState();
    _bind();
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
    if (SecurityScope.maybeOf(context)?.sealed == true) _retired = true;
  }

  @override
  void didUpdateWidget(VideoTimelineSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.captions != _captions) {
      _unbind(oldWidget.captions);
      _bind();
    } else if (oldWidget.timeline != widget.timeline ||
        oldWidget.initialPositionMs != widget.initialPositionMs) {
      _reset();
    }
  }

  @override
  void dispose() {
    _unbind(_captions);
    _scroll.dispose();
    _paused.dispose();
    super.dispose();
  }

  void _trackChanged() {
    if (_timed != _captions.cues.isNotEmpty ||
        (_timed && !identical(_rows, _captions.cues))) {
      setState(_reset);
    }
  }

  void _reset() {
    _timed = _captions.cues.isNotEmpty;
    _rows = _timed ? _captions.cues : widget.timeline.transcript;
    _markers = _rows.isEmpty;
    _sample = null;
    final position = widget.initialPositionMs;
    if (!_timed && position != null && _rows.isNotEmpty) {
      // A transcript without a decoder track has only the opening sample.
      // Find its last started line without building earlier rows.
      var first = 0, last = _rows.length;
      while (last - first > 1) {
        final middle = (first + last) ~/ 2;
        if (_rows[middle].startMs <= position) {
          first = middle;
        } else {
          last = middle;
        }
      }
      _sample = first;
    }
    _anchor();
  }

  void _anchor() {
    _paused.value = false;
    _line = null;
    _pivot = _current ?? 0;
    _viewKey = UniqueKey();
  }

  void _pause() {
    if (_moving || _paused.value || _current == null) return;
    _line = null;
    _paused.value = true;
  }

  void _follow() {
    _line = null;
    if (_queued || _paused.value || !_timed || _markers) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || _paused.value || !_timed || _markers) return;
      final line = _line;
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
        unawaited(position.ensureVisible(
          box,
          alignment: box.size.height > position.viewportDimension ? 0 : .4,
          duration: Duration.zero,
        ));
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
    final hasMarkers = widget.timeline.markers.isNotEmpty;
    return Column(
      children: [
        Padding(
          padding: Space.gutter,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _markers ? s.videoChapters : s.videoTranscript,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (!_markers && _current != null)
                ValueListenableBuilder<bool>(
                  valueListenable: _paused,
                  builder: (context, paused, _) => IconButton.filledTonal(
                    tooltip: _timed ? s.videoFollowCue : s.videoJumpToCue,
                    isSelected: _timed && !paused,
                    selectedIcon: const Icon(Icons.gps_fixed_rounded),
                    icon: const Icon(Icons.gps_not_fixed_rounded),
                    onPressed: () {
                      if (_timed && !paused) {
                        _pause();
                      } else {
                        setState(_anchor);
                      }
                    },
                  ),
                ),
              if (hasMarkers && _rows.isNotEmpty)
                IconButton(
                  tooltip: _markers ? s.videoTranscript : s.videoShowMarkers,
                  icon: Icon(_markers ? Icons.notes_rounded : Icons.flag_outlined),
                  onPressed: () {
                    setState(() => _markers = !_markers);
                    if (!_markers) _follow();
                  },
                ),
              IconButton(
                tooltip: s.close,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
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
                  child: _transcript(),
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
    );
  }

  Widget _chapters() => ListView.builder(
    primary: false,
    padding: Space.sheet,
    itemCount: widget.timeline.markers.length,
    itemBuilder: (context, index) {
      final s = context.l10n;
      final marker = widget.timeline.markers[index];
      return ListTile(
        title: Text(_name(s, marker.kind)),
        subtitle: Text(
          playbackTime(s, marker.startMs),
          textDirection: TextDirection.ltr,
        ),
        onTap: widget.seekable
            ? () => Navigator.pop(context, marker.startMs)
            : null,
        trailing: widget.seekable && marker.endMs > marker.startMs
            ? IconButton(
                onPressed: () => Navigator.pop(context, marker.endMs),
                tooltip: s.videoSkipSection,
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

  Widget _cue(int index) => IndexedSemantics(
    index: index,
    child: ListenableBuilder(
      listenable: Listenable.merge([
        _captions.focused,
        _captions,
        _captions.translationBatch,
      ]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final selected = _current == index;
        if (selected && !_paused.value) _line = context;
        final row = _rows[index];
        final adjusted = row.startMs + (_timed ? _captions.delay : 0);
        final time = adjusted < 0 ? 0 : adjusted;
        final translation = _timed ? _captions.translationAt(index) : null;
        return ListTile(
          selected: selected,
          selectedTileColor: theme.colorScheme.secondaryContainer,
          selectedColor: theme.colorScheme.onSecondaryContainer,
          shape: const RoundedRectangleBorder(borderRadius: Space.control),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                playbackTime(context.l10n, time),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: selected
                      ? theme.colorScheme.onSecondaryContainer
                      : theme.colorScheme.primary,
                ),
                textDirection: TextDirection.ltr,
              ),
              if (translation == null || _captions.bilingual) Text(row.text),
              if (translation != null) ...[
                if (_captions.bilingual) const SizedBox(height: Space.xs),
                Text(translation),
              ],
            ],
          ),
          onTap: widget.seekable ? () {
            if (_timed) _captions.seek(index);
            Navigator.pop(context, time);
          } : null,
        );
      },
    ),
  );
}
