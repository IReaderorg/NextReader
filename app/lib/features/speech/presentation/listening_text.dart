import 'package:characters/characters.dart' show CharacterRange;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../reader/domain/reader_options.dart';
import '../../reader/presentation/paged_chapter.dart';
import '../domain/passage.dart';
import '../domain/listening_style.dart';
import 'listening_appearance.dart';
import 'listening_viewport.dart';

/// Renders the same chapter text and offsets as the reader. Native callbacks
/// can arrive for every word. Rebuild the selectable text only on range changes.
class ListeningText extends StatefulWidget {
  const ListeningText({
    super.key,
    required this.passages,
    required this.offset,
    this.position,
    this.speechActive = true,
    this.canSeek = true,
    required this.focus,
    required this.highlight,
    this.followSpeech = true,
    this.revealRequest = 0,
    this.findRange,
    required this.style,
    required this.settings,
    required this.paged,
    required this.translated,
    required this.onSeek,
    required this.onBoundary,
    required this.toggleControls,
    required this.fullscreen,
  });
  final SpeechPassages passages;
  final int offset;
  final ValueListenable<int>? position;
  final bool speechActive;
  final bool canSeek;
  final SpokenRange? focus;
  final ReadingPreferences settings;
  final ListeningStyle style;
  final bool followSpeech;
  final int revealRequest;
  final TextRange? findRange;
  final bool highlight, paged, translated, fullscreen;
  final ValueChanged<int> onSeek;
  final ValueChanged<ReadingAction> onBoundary;
  final VoidCallback toggleControls;

  @override
  State<ListeningText> createState() => _ListeningTextState();
}

class _ListeningTextState extends State<ListeningText> {
  ChapterBody? _body;
  Offset? _down;
  bool _browsing = false;
  bool _stopped = false;
  int? _returnAt;
  TextRange? _match;

  bool get _following => !_stopped && !_browsing &&
      (widget.followSpeech || _returnAt != null || _match != null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _body = null;
  }

  @override
  void didUpdateWidget(ListeningText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedText = widget.passages.text != oldWidget.passages.text ||
        widget.translated != oldWidget.translated;
    // Reveal the exact match once, even when continuous follow is off.
    // Subsequent speech ranges and manual browsing resume normal behavior.
    if (widget.revealRequest != oldWidget.revealRequest && !changedText) {
      _match = widget.findRange;
    } else if (_match != null && (changedText || widget.focus != oldWidget.focus ||
        widget.speechActive != oldWidget.speechActive)) {
      _match = null;
      _body = null;
    }
    if (changedText ||
        widget.revealRequest != oldWidget.revealRequest ||
        widget.followSpeech != oldWidget.followSpeech ||
        widget.paged != oldWidget.paged) {
      _browsing = false;
      _returnAt = null;
      _down = null;
      _body = null;
    }
    // An idle transport falls back to the first paragraph. Leave the
    // viewport where it was until a real start or a new selection.
    if (changedText || widget.speechActive ||
        widget.revealRequest != oldWidget.revealRequest ||
        (_stopped && widget.offset != oldWidget.offset)) {
      if (_stopped) _body = null;
      _stopped = false;
    } else if (oldWidget.speechActive) {
      _stopped = true;
      _body = null;
    }
    if (_returnAt != null &&
        (widget.focus != oldWidget.focus || !widget.speechActive)) {
      _returnAt = null;
      _body = null;
    }
    if (((widget.highlight || _following) &&
            widget.focus != oldWidget.focus) ||
        widget.passages != oldWidget.passages ||
        widget.style != oldWidget.style ||
        widget.followSpeech != oldWidget.followSpeech ||
        widget.highlight != oldWidget.highlight) {
      _body = null;
    }
  }

  bool _onScroll(ScrollNotification event) {
    if (_browsing || event.depth != 0) return false;
    // Take ownership as soon as the drag starts, before another passage
    // can interrupt it. Scrollbar and keyboard jumps originate in input
    // callbacks. The shared text and page reveals run after layout.
    final manual = event is ScrollStartNotification &&
            (event.dragDetails != null ||
                SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) ||
        event is UserScrollNotification &&
            event.direction != ScrollDirection.idle ||
        event is ScrollUpdateNotification && event.dragDetails != null;
    if (manual) {
      setState(() {
        _browsing = true;
        _match = null;
        _returnAt = null;
        _body = null;
      });
    }
    return false;
  }

  void _returnToSpeech() {
    final focus = widget.focus;
    if (!widget.speechActive || focus == null) return;
    // The live cursor can be many lines beyond the last passage rebuild.
    // Reveal the remaining part of this passage without issuing a seek.
    final cursor = (widget.position?.value ?? widget.offset)
        .clamp(focus.start, focus.end - 1);
    final start = CharacterRange.at(widget.passages.text, cursor, cursor + 1)
        .stringBeforeLength;
    setState(() {
      _browsing = false;
      _returnAt = start;
      _body = null;
    });
  }

  void _seek(int offset) {
    if (_browsing || _stopped || _returnAt != null || _match != null) {
      setState(() {
        _match = null;
        _stopped = false;
        _returnAt = null;
        _browsing = false;
        _body = null;
      });
    }
    widget.onSeek(offset);
  }

  void _seekParagraph(int offset) {
    if (widget.fullscreen || !widget.canSeek) return;
    final target = widget.passages.atOrNear(offset);
    if (target != null) _seek(target.start);
  }

  ChapterBody _content(BuildContext context) {
    final text = widget.passages.text;
    final range = !_stopped && (widget.highlight || _following)
        ? widget.focus
        : null;
    final colors = Theme.of(context).colorScheme;
    final mark = listeningMark(widget.style, colors);
    return ChapterBody(
      text: text,
      focus: _match ?? (range == null
          ? null
          : TextRange(start: _returnAt ?? range.start, end: range.end)),
      followFocus: _following,
      focusStyle: widget.highlight ? mark : null,
      onTapOffset: _seekParagraph,
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.passages.text;
    final settings = widget.settings;
    final labels = context.l10n;
    if (widget.passages.first == null) {
      return Center(child: Text(labels.noContentAvailable));
    }
    final cursor = _match?.start ?? _returnAt ?? widget.position?.value ?? widget.offset;
    final fraction = (cursor / text.length).clamp(0.0, 1.0);
    final padding = EdgeInsets.symmetric(
      horizontal: MediaQuery.sizeOf(context).width >= Space.rail
          ? Space.section
          : Space.lg,
      vertical: Space.lg,
    );
    final body = _body ??= _content(context);
    final content = widget.paged
        ? Padding(
            padding: padding,
            child: PagedChapter(
              content: body,
              initialFraction: fraction,
              transitions: settings.readerOptions.transitions,
              onBoundary: widget.onBoundary,
              onProgress: (_) {},
            ),
          )
        : ListeningViewport(
            content: body,
            cursor: cursor,
            padding: padding,
          );
    return ReaderPaper(
      settings: settings,
      child: SafeArea(
        top: widget.fullscreen,
        bottom: widget.fullscreen,
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (e) => _down = e.position,
                      onPointerCancel: (_) => _down = null,
                      onPointerUp: (e) {
                        final down = _down;
                        _down = null;
                        if (!widget.fullscreen ||
                            down == null ||
                            (down - e.position).distance > 10) {
                          return;
                        }
                        widget.toggleControls();
                      },
                      child: SizedBox.expand(child: content),
                    ),
                  ),
                  if (widget.speechActive && widget.focus != null &&
                      !_following && (_browsing || widget.focus != widget.passages.first))
                    PositionedDirectional(
                      end: Space.lg,
                      bottom: Space.sm,
                      child: IconButton.filledTonal(
                        tooltip: labels.listeningFlowReturnToSpeech,
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                        onPressed: _returnToSpeech,
                        icon: const Icon(Icons.my_location_rounded),
                      ),
                    ),
                ],
              ),
            ),
            if (!widget.fullscreen)
              _ListeningProgress(
                passages: widget.passages,
                offset: widget.offset,
                position: widget.position,
                translated: widget.translated,
                seek: widget.canSeek ? _seek : null,
              ),
          ],
        ),
      ),
    );
  }
}

/// Keep drag previews local. Only a completed gesture may request a new
/// passage, and the chapter must still own the gesture at release.
class _ListeningProgress extends StatefulWidget {
  const _ListeningProgress({
    required this.passages,
    required this.offset,
    required this.position,
    required this.translated,
    required this.seek,
  });

  final SpeechPassages passages;
  final int offset;
  final ValueListenable<int>? position;
  final bool translated;
  final ValueChanged<int>? seek;

  @override
  State<_ListeningProgress> createState() => _ListeningProgressState();
}

class _ListeningProgressState extends State<_ListeningProgress> {
  double? _drag;
  final _thumb = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    widget.position?.addListener(_updateThumb);
    _updateThumb();
  }

  // Keep the native cursor exact for seeking. Only repaint the track when
  // playback has moved visibly, even within a very long spoken paragraph.
  void _updateThumb() {
    if (_drag != null) return;
    final last = widget.passages.text.length - 1;
    final cursor = widget.position?.value ?? widget.offset;
    final fraction = last <= 0 ? 0.0 : (cursor / last).clamp(0.0, 1.0);
    if (fraction == 0 || fraction == 1 ||
        (fraction - _thumb.value).abs() >= 1 / 680 ||
        (fraction * 100).round() != (_thumb.value * 100).round()) {
      _thumb.value = fraction;
    }
  }

  @override
  void dispose() {
    widget.position?.removeListener(_updateThumb);
    _thumb.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_ListeningProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.position != oldWidget.position) {
      oldWidget.position?.removeListener(_updateThumb);
      widget.position?.addListener(_updateThumb);
    }
    if (widget.passages != oldWidget.passages ||
        widget.position != oldWidget.position ||
        widget.seek == null) {
      _drag = null;
    }
    _updateThumb();
  }

  int _offset(double fraction) =>
      (fraction * (widget.passages.text.length - 1)).round();

  void _release(double value) {
    if (_drag == null) return;
    setState(() => _drag = null);
    _updateThumb();
    if (widget.seek == null) return;
    final target = widget.passages.atOrNear(_offset(value));
    if (target != null) widget.seek!(target.start);
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final position = widget.position;
    final number = widget.passages.progress(
      _drag == null ? widget.offset : _offset(_drag!),
    );
    final slider = position != null && number.total > 1;
    final caption = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            labels.chapterRatio(number.current, number.total),
            style: Theme.of(context).textTheme.labelSmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (widget.translated) ...[
          const SizedBox(width: Space.xs),
          Icon(
            Icons.translate_rounded,
            size: 14,
            semanticLabel: labels.translated,
          ),
        ],
      ],
    );
    if (!slider) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.sm),
        child: caption,
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: Space.lg),
        child: Row(
          children: [
            Expanded(
              child: ValueListenableBuilder<double>(
                valueListenable: _thumb,
                builder: (context, fraction, _) => Slider(
                  key: const Key('listening-progress'),
                  value: _drag ?? fraction,
                  semanticFormatterCallback: (value) =>
                      labels.readerProgressPercent((value * 100).round()),
                  onChanged: widget.seek == null
                      ? null
                      : (value) => setState(() => _drag = value),
                  onChangeEnd: widget.seek == null ? null : _release,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .35,
              ),
              child: caption,
            ),
          ],
        ),
      ),
    );
  }
}
