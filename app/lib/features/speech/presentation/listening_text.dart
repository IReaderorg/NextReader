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
import '../../reader/presentation/reader_chapter.dart' show ReaderCounter;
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
    this.seeking = false,
    required this.focus,
    required this.highlight,
    this.followSpeech = true,
    this.revealRequest = 0,
    this.findRange,
    required this.style,
    required this.settings,
    required this.paged,
    this.pageJumps,
    this.pageCurrent,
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
  final bool seeking;
  final SpokenRange? focus;
  final ReadingPreferences settings;
  final ListeningStyle style;
  final bool followSpeech;
  final int revealRequest;
  final TextRange? findRange;
  final bool highlight, paged, translated, fullscreen;
  final Listenable? pageJumps;
  final bool Function()? pageCurrent;
  final ValueChanged<int> onSeek;
  final ValueChanged<ReadingAction> onBoundary;
  final VoidCallback toggleControls;

  @override
  State<ListeningText> createState() => _ListeningTextState();
}

class _ListeningTextState extends State<ListeningText> {
  ChapterBody? _body;
  final _pager = GlobalKey<PagedChapterState>();
  final _pages = ValueNotifier<PageProgress?>(null);
  bool _choosingPage = false;
  int? _progressPointer;
  bool _browsedDuringSeek = false;
  ({int pointer, Offset origin, VoidCallback toggle})? _down;
  bool _browsing = false;
  bool _stopped = false;
  TextRange? _returned;
  TextRange? _match;

  bool get _following =>
      !_stopped &&
      !_browsing &&
      !_choosingPage &&
      _progressPointer == null &&
      !widget.seeking &&
      (widget.followSpeech || _returned != null || _match != null);

  bool get _canReturn {
    if (_choosingPage ||
        widget.seeking ||
        _progressPointer != null ||
        !widget.speechActive) {
      return false;
    }
    if (_browsing) return true;
    final match = _match;
    if (match != null) {
      final cursor = widget.position?.value ?? widget.offset;
      return cursor < match.start || cursor >= match.end;
    }
    return !_following &&
        widget.focus != null &&
        widget.focus != widget.passages.first;
  }

  @override
  void initState() {
    super.initState();
    widget.pageJumps?.addListener(_jumpToPage);
  }

  @override
  void dispose() {
    widget.pageJumps?.removeListener(_jumpToPage);
    _pages.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _body = null;
  }

  @override
  void didUpdateWidget(ListeningText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedText =
        widget.passages.text != oldWidget.passages.text ||
        widget.translated != oldWidget.translated;
    if (widget.pageJumps != oldWidget.pageJumps) {
      oldWidget.pageJumps?.removeListener(_jumpToPage);
      widget.pageJumps?.addListener(_jumpToPage);
    }
    if (widget.fullscreen != oldWidget.fullscreen ||
        widget.position != oldWidget.position ||
        widget.passages != oldWidget.passages) {
      _down = null;
    }
    if (changedText || widget.paged != oldWidget.paged) _pages.value = null;
    if (widget.seeking != oldWidget.seeking) _body = null;
    if (_progressPointer != null &&
        (!widget.canSeek ||
            widget.fullscreen ||
            widget.passages != oldWidget.passages ||
            widget.position != oldWidget.position ||
            changedText ||
            widget.paged != oldWidget.paged)) {
      _progressPointer = null;
      _body = null;
    }
    final reveal =
        widget.revealRequest != oldWidget.revealRequest && !_browsedDuringSeek;
    if (!widget.seeking || changedText) _browsedDuringSeek = false;
    // Reveal the exact match once, even when continuous follow is off.
    // Subsequent speech ranges and manual browsing resume normal behavior.
    if (reveal && !changedText) {
      _match = widget.findRange;
    } else if (_match != null &&
        (widget.findRange == null ||
            changedText ||
            widget.focus != oldWidget.focus ||
            widget.speechActive != oldWidget.speechActive)) {
      _match = null;
      _body = null;
    }
    if (changedText ||
        reveal ||
        widget.followSpeech != oldWidget.followSpeech ||
        widget.paged != oldWidget.paged) {
      _browsing = false;
      _returned = null;
      _down = null;
      _body = null;
    }
    // An idle transport falls back to the first paragraph. Leave the
    // viewport where it was until a real start or a new selection.
    if (changedText ||
        widget.speechActive ||
        reveal ||
        (_stopped && widget.offset != oldWidget.offset)) {
      if (_stopped) _body = null;
      _stopped = false;
    } else if (oldWidget.speechActive) {
      _stopped = true;
      _body = null;
    }
    if (_returned != null &&
        (widget.focus != oldWidget.focus || !widget.speechActive)) {
      _returned = null;
      _body = null;
    }
    if (((widget.highlight || _following) && widget.focus != oldWidget.focus) ||
        widget.passages != oldWidget.passages ||
        widget.style != oldWidget.style ||
        widget.followSpeech != oldWidget.followSpeech ||
        widget.highlight != oldWidget.highlight) {
      _body = null;
    }
  }

  void _browse() {
    if (widget.seeking) _browsedDuringSeek = true;
    _browsing = true;
    _match = null;
    _returned = null;
    _body = null;
  }

  Future<void> _jumpToPage() async {
    final pager = _pager.currentState;
    final from = _pages.value;
    final permitted = widget.pageCurrent;
    final passages = widget.passages;
    final reveal = widget.revealRequest;
    final translated = widget.translated;
    bool current() =>
        mounted &&
        widget.paged &&
        !widget.fullscreen &&
        widget.pageCurrent != null &&
        permitted?.call() == true &&
        identical(pager, _pager.currentState) &&
        identical(passages, widget.passages) &&
        translated == widget.translated &&
        reveal == widget.revealRequest;
    if (_choosingPage ||
        _down != null ||
        _progressPointer != null ||
        pager == null ||
        from == null ||
        from.count < 2 ||
        !current() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    // The player can publish a newer spoken range as the dialog pops,
    // before the pager commits the user's choice at the end of the frame.
    setState(() {
      _choosingPage = true;
      _body = null;
    });
    try {
      await pager.jumpToPage(current: current);
    } finally {
      if (mounted) {
        final to = _pages.value;
        setState(() {
          _choosingPage = false;
          _body = null;
          if (current() &&
              to != null &&
              to.count == from.count &&
              to.page != from.page) {
            _browse();
          }
        });
      }
    }
  }

  bool _onScroll(ScrollNotification event) {
    if (_browsing && (!widget.seeking || _browsedDuringSeek) ||
        _choosingPage ||
        event.depth != 0) {
      return false;
    }
    // Take ownership as soon as the drag starts, before another passage
    // can interrupt it. Scrollbar and keyboard jumps originate in input
    // callbacks. The shared text and page reveals run after layout.
    final manual =
        event is ScrollStartNotification &&
            (event.dragDetails != null ||
                SchedulerBinding.instance.schedulerPhase ==
                    SchedulerPhase.idle) ||
        event is UserScrollNotification &&
            event.direction != ScrollDirection.idle ||
        event is ScrollUpdateNotification && event.dragDetails != null;
    if (manual) setState(_browse);
    return false;
  }

  void _returnToSpeech() {
    if (!_canReturn || ModalRoute.isCurrentOf(context) == false) return;
    final at = widget.position?.value ?? widget.offset;
    // Pausing on a paragraph separator can leave no highlighted range.
    // Resolve the nearest spoken passage only for this explicit return.
    final focus = widget.focus ?? widget.passages.atOrNear(at);
    if (focus == null) return;
    // The live cursor can be many lines beyond the last passage rebuild.
    // Reveal the remaining part of this passage without issuing a seek.
    final cursor = at.clamp(focus.start, focus.end - 1);
    final start = CharacterRange.at(
      widget.passages.text,
      cursor,
      cursor + 1,
    ).stringBeforeLength;
    setState(() {
      _browsing = false;
      _match = null;
      _returned = TextRange(start: start, end: focus.end);
      _body = null;
    });
  }

  void _seekParagraph(int offset) {
    if (widget.fullscreen || !widget.canSeek) return;
    final target = widget.passages.atOrNear(offset);
    if (target != null) widget.onSeek(target.start);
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
      focus:
          _match ??
          _returned ??
          (range == null
              ? null
              : TextRange(start: range.start, end: range.end)),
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
    final cursor =
        _match?.start ??
        _returned?.start ??
        widget.position?.value ??
        widget.offset;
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
              key: _pager,
              content: body,
              initialFraction: fraction,
              transitions: settings.readerOptions.transitions,
              onBoundary: widget.onBoundary,
              onPartialProgress: (_) => _pages.value = null,
              onProgress: (page) {
                final old = _pages.value;
                if (old?.page != page.page || old?.count != page.count) {
                  _pages.value = page;
                }
              },
            ),
          )
        : ListeningViewport(content: body, cursor: cursor, padding: padding);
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
                      onPointerDown: (event) {
                        _down = _down == null
                            ? (
                                pointer: event.pointer,
                                origin: event.position,
                                toggle: widget.toggleControls,
                              )
                            : null;
                      },
                      onPointerCancel: (_) => _down = null,
                      onPointerUp: (event) {
                        final down = _down;
                        _down = null;
                        if (!widget.fullscreen ||
                            down == null ||
                            down.pointer != event.pointer ||
                            (down.origin - event.position).distance > 10) {
                          return;
                        }
                        // Use the session guard that owned the initial touch.
                        down.toggle();
                      },
                      child: RepaintBoundary(
                        child: SizedBox.expand(child: content),
                      ),
                    ),
                  ),
                  if (_canReturn)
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
            if (!widget.fullscreen) _progress(context),
          ],
        ),
      ),
    );
  }

  void _scrub(int? pointer) {
    if (pointer == _progressPointer) return;
    setState(() {
      _progressPointer = pointer;
      _body = null;
    });
  }

  void _beginScrub(int pointer) {
    if (mounted &&
        widget.canSeek &&
        !widget.fullscreen &&
        _progressPointer == null) {
      _scrub(pointer);
    }
  }

  bool _endScrub(int pointer) {
    if (!mounted || _progressPointer != pointer) return false;
    _scrub(null);
    return true;
  }

  Widget _progress(BuildContext context) {
    final progress = _ListeningProgress(
      passages: widget.passages,
      offset: widget.offset,
      position: widget.position,
      translated: widget.translated,
      seek: widget.canSeek ? widget.onSeek : null,
      beginScrub: _beginScrub,
      endScrub: _endScrub,
    );
    if (!widget.paged) return progress;
    // Reserve the same height during measurement and after the count arrives.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: Row(
        children: [
          Expanded(flex: 2, child: progress),
          Flexible(
            child: SizedBox(
              height: Space.target,
              child: ValueListenableBuilder<PageProgress?>(
                valueListenable: _pages,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.menu_book_outlined, size: 18),
                      const SizedBox(width: Space.xs),
                      ReaderCounter(
                        index: 0,
                        count: 0,
                        pages: _pages,
                        active: false,
                      ),
                    ],
                  ),
                ),
                builder: (context, page, counter) {
                  if (page == null) return const SizedBox.shrink();
                  if (page.count < 2) {
                    return Padding(
                      padding: const EdgeInsets.all(Space.sm),
                      child: counter,
                    );
                  }
                  return Tooltip(
                    message: context.l10n.imageReaderJump,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size.square(Space.target),
                      ),
                      onPressed: widget.pageCurrent == null || _choosingPage
                          ? null
                          : _jumpToPage,
                      child: counter!,
                    ),
                  );
                },
              ),
            ),
          ),
        ],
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
    required this.beginScrub,
    required this.endScrub,
  });

  final SpeechPassages passages;
  final int offset;
  final ValueListenable<int>? position;
  final bool translated;
  final ValueChanged<int>? seek;
  final ValueChanged<int> beginScrub;
  final bool Function(int pointer) endScrub;

  @override
  State<_ListeningProgress> createState() => _ListeningProgressState();
}

class _ListeningProgressState extends State<_ListeningProgress> {
  double? _drag;
  ValueChanged<int>? _commit;
  final _thumb = ValueNotifier<double>(0);
  int? _countedOffset;
  late ({int current, int total}) _number;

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
    if (fraction == 0 ||
        fraction == 1 ||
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
    if (widget.passages != oldWidget.passages) _countedOffset = null;
    if (widget.passages != oldWidget.passages ||
        widget.position != oldWidget.position ||
        widget.translated != oldWidget.translated ||
        widget.seek == null) {
      _drag = null;
      _commit = null;
    }
    _updateThumb();
  }

  int _offset(double fraction) =>
      (fraction * (widget.passages.text.length - 1)).round();

  void _release(double value) {
    final commit = _commit;
    _commit = null;
    if (_drag == null || commit == null) return;
    setState(() => _drag = null);
    _updateThumb();
    if (widget.seek == null) return;
    final target = widget.passages.atOrNear(_offset(value));
    if (target != null) commit(target.start);
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final position = widget.position;
    final cursor = _drag == null
        ? position?.value ?? widget.offset
        : _offset(_drag!);
    if (_countedOffset != cursor) {
      _number = widget.passages.progress(cursor);
      _countedOffset = cursor;
    }
    final number = _number;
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
    // Only the enabled slider owns a scrub. Tapping a counter must not
    // suspend following or recreate the current text window.
    final track = Listener(
      onPointerDown: widget.seek == null
          ? null
          : (event) => widget.beginScrub(event.pointer),
      onPointerUp: (event) => widget.endScrub(event.pointer),
      onPointerCancel: (event) {
        if (!widget.endScrub(event.pointer)) return;
        _commit = null;
        if (_drag == null) return;
        setState(() => _drag = null);
        _updateThumb();
      },
      child: RepaintBoundary(
        child: ValueListenableBuilder<double>(
          valueListenable: _thumb,
          builder: (context, fraction, _) => Slider(
            key: const Key('listening-progress'),
            value: _drag ?? fraction,
            semanticFormatterCallback: (value) =>
                labels.readerProgressPercent((value * 100).round()),
            // A rebuild can replace the callback while the pointer
            // is held. Keep the original chapter and session guards.
            onChangeStart: widget.seek == null
                ? null
                : (_) => _commit = widget.seek,
            onChanged: widget.seek == null
                ? null
                : (value) {
                    if (_commit != null) setState(() => _drag = value);
                  },
            onChangeEnd: widget.seek == null ? null : _release,
          ),
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: Space.lg),
        child: LayoutBuilder(
          builder: (context, box) => Row(
            children: [
              Expanded(child: track),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (MediaQuery.sizeOf(context).width * .35).clamp(
                    0.0,
                    box.maxWidth / 2,
                  ),
                ),
                child: caption,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
