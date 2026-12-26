import 'package:nextreader/design/motion.dart';

import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../domain/chapter_stream.dart';
import 'reader_chapter.dart';

/// The parent owns chapter actions and position writes. This list reports
/// the first visible section only after layout, never when prefetch completes.
class InfiniteReader extends StatefulWidget {
  const InfiniteReader({
    super.key,
    required this.controller,
    required this.anchor,
    this.initialFraction = 0,
    this.focus,
    required this.count,
    required this.available,
    required this.read,
    required this.body,
    required this.progress,
    required this.horizontal,
    required this.vertical,
    this.right,
    this.bottom,
    required this.onBoundary,
  });
  final ScrollController controller;
  final ReaderSection anchor;
  final double initialFraction;
  /// The active chapter's speech return. NotebookBody owns the actual reveal.
  final TextRange? focus;
  final int count;
  final double horizontal, vertical;
  final double? right, bottom;
  final bool Function(int) available;
  final Future<ReaderSection> Function(int) read;
  final Widget Function(ReaderSection) body;
  final void Function(ReaderSection, double) progress;
  final VoidCallback onBoundary;

  @override
  State<InfiniteReader> createState() => InfiniteReaderState();
}

typedef _Bounds = ({double start, double height});

enum _RevealPhase { waitingForCaret, measuring }

class InfiniteReaderState extends State<InfiniteReader> {
  late final _stream = ChapterStream(
    anchor: widget.anchor,
    count: widget.count,
    available: widget.available,
    read: widget.read,
  );
  final _mounted = <int, _BlockState>{};
  final _heights = <int, double>{};
  bool _queued = false;
  _RevealPhase? _reveal;
  double? _revealedPixels;
  ({int index, double fraction, double? pixels})? _restore;

  @override
  void initState() {
    super.initState();
    if (widget.focus != null) {
      _beginReveal();
    } else if (widget.initialFraction > 0) {
      _restore = (
        index: widget.anchor.index,
        fraction: widget.initialFraction,
        pixels: null,
      );
    }
    viewportChanged();
    unawaited(_append());
  }

  @override
  void didUpdateWidget(InfiniteReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus == widget.focus &&
        oldWidget.anchor.index == widget.anchor.index) {
      return;
    }
    _revealedPixels = null;
    _reveal = null;
    if (widget.focus != null) _beginReveal();
  }

  void _beginReveal() {
    _restore = null;
    _reveal = _RevealPhase.waitingForCaret;
    viewportChanged();
  }

  @override
  void dispose() {
    _stream.dispose();
    super.dispose();
  }

  Future<void> _append() async {
    if (_stream.loading || !_stream.hasMore) return;
    await _stream.append();
    if (mounted) {
      setState(() {});
      viewportChanged();
    }
  }

  _Bounds? _measure(_BlockState row) {
    if (!row.mounted || row.part == null) return null;
    final box = row.context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.height == 0) {
      return null;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    final height = box.size.height;
    _heights[row.widget.index] = height;
    return (start: viewport.getOffsetToReveal(box, 0).offset, height: height);
  }

  // Restore against the chapter's measured bounds, never the estimated
  // length of the list. A scroll or an explicit seek takes precedence.
  void preservePosition(int index, double fraction) {
    if (_reveal != null || widget.controller.positions.length != 1) return;
    final pos = widget.controller.position;
    if (!pos.hasPixels || pos.isScrollingNotifier.value) return;
    _restore = (index: index, fraction: fraction, pixels: pos.pixels);
    viewportChanged();
  }

  void viewportChanged() {
    if (_queued || !mounted) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || widget.controller.positions.length != 1) return;
      if (_reveal == _RevealPhase.waitingForCaret) {
        // ChapterBody reveals its caret after layout, possibly later in this
        // same callback queue. Measure next frame even if no scroll occurred.
        _reveal = _RevealPhase.measuring;
        viewportChanged();
        return;
      }
      final pos = widget.controller.position;
      if (!pos.hasContentDimensions) return;
      if (_reveal == _RevealPhase.measuring) {
        _reveal = null;
        _revealedPixels = pos.pixels;
      } else if (_revealedPixels != pos.pixels) {
        _revealedPixels = null;
      }
      final restore = _restore;
      _restore = null;
      if (restore != null &&
          restore.index == widget.anchor.index &&
          !pos.isScrollingNotifier.value &&
          (restore.pixels == null || restore.pixels == pos.pixels)) {
        final row = _mounted[restore.index];
        final bounds = row == null ? null : _measure(row);
        if (bounds != null && _jump(pos, bounds, restore.fraction)) {
          viewportChanged();
          return;
        }
      }
      final top = pos.pixels.clamp(0.0, pos.maxScrollExtent);
      final bottom = top + pos.viewportDimension;
      final focused = _revealedPixels != null;
      final atEnd = !focused && !_stream.hasMore && top > 0 && pos.extentAfter < .5;
      ReaderSection? visible;
      double fraction = 0;
      for (final row in _mounted.values) {
        final bounds = _measure(row);
        if (bounds == null) continue;
        final last = row.widget.index == _stream.last;
        final start = bounds.start;
        if (last && _stream.hasMore && start + bounds.height * .75 <= bottom) {
          unawaited(_append());
        }
        // The focused line is inset from the top. On a short chapter the
        // top or the end of the viewport can belong to another section.
        if (atEnd && last) {
          visible = row.part;
          fraction = 1;
          break;
        }
        final selected = focused
            ? row.widget.index == widget.anchor.index &&
                start < bottom && start + bounds.height > top
            : start <= top + .01 && start + bounds.height > top + .01;
        if (selected) {
          visible = row.part;
          fraction = ((top - start) / bounds.height).clamp(0.0, 1.0);
        }
      }
      if (visible != null) widget.progress(visible, fraction);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Auto-scroll targets one section even as later content changes the
  /// estimated scroll extent of this lazy list.
  double? get sectionEnd {
    final row = _mounted[widget.anchor.index];
    final bounds = row == null ? null : _measure(row);
    return bounds == null ? null : bounds.start + bounds.height;
  }

  bool _jump(ScrollPosition pos, _Bounds bounds, double fraction) {
    final end = bounds.height - (fraction >= 1 ? .1 : 0);
    final target = (bounds.start + fraction * end).clamp(0.0, pos.maxScrollExtent);
    if ((target - pos.pixels).abs() <= .01) return false;
    pos.jumpTo(target);
    return true;
  }

  void seek(double fraction) {
    _reveal = null;
    _revealedPixels = null;
    _restore = null;
    final row = _mounted[widget.anchor.index];
    if (row == null || widget.controller.positions.length != 1) return;
    final bounds = _measure(row);
    if (bounds == null) return;
    final pos = widget.controller.position;
    if (!pos.hasContentDimensions) return;
    _jump(pos, bounds, fraction);
    viewportChanged();
  }

  Future<void> _advance() async {
    // A tall viewport can show the end of the book and several whole chapters
    // at once. The footer acts on the final section visible above that button.
    final last = _stream.last;
    ReaderSection section;
    try {
      section = _mounted[last]?.part ?? await _stream.recall(last);
    } on Object {
      if (mounted) notify(context, context.l10n.tryAgain);
      return;
    }
    if (!mounted || _stream.last != last) return;
    widget.progress(section, 1);
    widget.onBoundary();
  }

  Widget _footer(BuildContext context) {
    if (_stream.hasMore) {
      return const Padding(
        padding: EdgeInsets.all(Space.lg),
        child: Center(child: LoadingSpinner()),
      );
    }
    final complete = _stream.last + 1 == widget.count;
    return ReaderChapterEnd(
      complete: complete,
      interrupted: !complete,
      onPressed: _advance,
    );
  }

  @override
  Widget build(BuildContext context) => ChapterList(
    key: const Key('reader-infinite'),
    controller: widget.controller,
    padding: EdgeInsets.only(
      left: widget.horizontal,
      right: widget.right ?? widget.horizontal,
    ),
    count: _stream.last - _stream.first + 2,
    row: (context, position) {
      final index = _stream.first + position;
      if (index > _stream.last) return _footer(context);
      return _Block(
        key: ValueKey('reader-stream-$index'),
        owner: this,
        index: index,
      );
    },
  );
}

class _Block extends StatefulWidget {
  const _Block({required super.key, required this.owner, required this.index});
  final InfiniteReaderState owner;
  final int index;
  @override
  State<_Block> createState() => _BlockState();
}

class _BlockState extends State<_Block> {
  ReaderSection? part;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    final owner = widget.owner;
    owner._mounted[widget.index] = this;
    part = owner._stream.cached(widget.index);
    if (part == null) {
      // A jump can cross many rows in a single layout. Only recall the ones
      // that survived the sliver's final cache and visibility decisions.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_recall());
      });
    }
    owner.viewportChanged();
  }

  Future<void> _recall() async {
    if (failed) setState(() => failed = false);
    try {
      final loaded = await widget.owner._stream.recall(widget.index);
      if (mounted) setState(() => part = loaded);
    } on Object {
      if (mounted) setState(() => failed = true);
    }
    if (mounted) widget.owner.viewportChanged();
  }

  @override
  void dispose() {
    final rows = widget.owner._mounted;
    if (identical(rows[widget.index], this)) rows.remove(widget.index);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final section = part;
    final owner = widget.owner;
    if (section == null) {
      return SizedBox(
        height: owner._heights[widget.index] ?? Space.target,
        child: Center(
          child: failed
              ? TextButton(onPressed: _recall, child: Text(context.l10n.retry))
              : const LoadingSpinner(),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        top: owner.widget.vertical,
        bottom: owner.widget.bottom ?? owner.widget.vertical,
      ),
      child: owner.widget.body(section),
    );
  }
}
