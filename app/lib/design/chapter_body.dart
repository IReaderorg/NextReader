import 'package:flutter/rendering.dart'
    show
        FlexParentData,
        PaintingContext,
        RenderAbstractViewport,
        RenderEditable,
        RenderFlex,
        RenderObject;
import 'package:material_ui/material_ui.dart';

import '../features/reader/domain/reader_options.dart';
import '../features/reader/presentation/word_emphasis.dart';
import '../l10n/app_strings.dart';
import '../settings.dart';
import 'controls.dart' show copyText;

class ReaderPaper extends StatelessWidget {
  const ReaderPaper({
    super.key,
    required this.settings,
    this.backdrop,
    required this.child,
  });
  final ReadingPreferences settings;
  final RawImage? backdrop;
  final Widget child;

  static bool hasPhoto(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PhotoLayer>()?.visible ??
      false;

  // A translucent note over a photo would combine three independent colors.
  // Flatten the same tint onto the paper and check that exact background.
  static TextStyle photoHighlight(Color tint, ColorScheme colors) {
    final background = Color.alphaBlend(tint, colors.onPrimary);
    return TextStyle(
      color: _ink(background, colors.primary, 4.5),
      backgroundColor: background,
    );
  }

  static Color _ink(Color paper, Color requested, double minimum) {
    final light = paper.computeLuminance();
    final dark = requested.computeLuminance();
    final ratio = light > dark
        ? (light + .05) / (dark + .05)
        : (dark + .05) / (light + .05);
    if (ratio >= minimum) return requested;
    return light > .18 ? Colors.black : Colors.white;
  }

  // Every composited pixel lies between the black and white extremes.
  // Keep the text on one side of that range with at least 4.5:1 contrast.
  static Color _veil(Color paper, Color ink) {
    final text = ink.computeLuminance() + .05;
    for (final alpha in const [.55, .65, .75, .85, .92, .97]) {
      final tint = paper.withValues(alpha: alpha);
      final darkest =
          Color.alphaBlend(tint, Colors.black).computeLuminance() + .05;
      final lightest =
          Color.alphaBlend(tint, Colors.white).computeLuminance() + .05;
      if (darkest / text >= 4.5 || text / lightest >= 4.5) return tint;
    }
    return paper;
  }

  @override
  Widget build(BuildContext context) {
    final options = settings.readerOptions;
    final image = backdrop;
    final visible = image?.image != null;
    final ambient = !visible && options.paper == null && options.ink == null;
    if (image == null && ambient) return child;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final paper = options.paper == null
        ? colors.surface
        : Color(options.paper!);
    final requested = options.ink == null
        ? colors.onSurface
        : Color(options.ink!);
    final ink = _ink(paper, requested, visible ? 4.5 : 1.5);
    // Keep the chapter mounted through a late decode or visibility change.
    final content = image == null
        ? child
        : Stack(
            fit: StackFit.passthrough,
            children: [
              if (visible)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: ClipRect(
                        child: DecoratedBox(
                          key: const Key('reader-backdrop-veil'),
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(color: _veil(paper, ink)),
                          child: image,
                        ),
                      ),
                    ),
                  ),
                ),
              child,
            ],
          );
    return ColoredBox(
      color: ambient ? Colors.transparent : paper,
      child: Theme(
        data: ambient
            ? theme
            : theme.copyWith(
                // The chapter counter and focused ranges also use this paper.
                colorScheme: visible
                    ? colors.copyWith(primary: ink, onPrimary: paper)
                    : colors,
                textTheme: theme.textTheme.apply(
                  bodyColor: ink,
                  displayColor: ink,
                ),
              ),
        child: DefaultTextStyle.merge(
          style: ambient ? const TextStyle() : TextStyle(color: ink),
          child: image == null
              ? content
              : _PhotoLayer(visible: visible, child: content),
        ),
      ),
    );
  }
}

class _PhotoLayer extends InheritedWidget {
  const _PhotoLayer({required this.visible, required super.child});
  final bool visible;

  @override
  bool updateShouldNotify(_PhotoLayer oldWidget) =>
      oldWidget.visible != visible;
}

class ReadingScope extends InheritedNotifier<ReadingPreferences> {
  const ReadingScope({
    super.key,
    required ReadingPreferences preferences,
    required super.child,
  }) : super(notifier: preferences);

  static ReadingPreferences? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadingScope>()?.notifier;
}

/// Plain live chapters and annotated library chapters share typography,
/// selection, platform menus, and exact offset navigation.
class ChapterBody extends StatefulWidget {
  const ChapterBody({
    super.key,
    required this.text,
    this.spans,
    this.focus,
    this.focusStyle,
    this.followFocus = true,
    this.onAnnotate,
    this.onTranslate,
    this.onTapOffset,
    this._source,
  });
  final ({String text, int offset})? _source;
  final String text;
  final List<TextSpan>? spans;
  final TextRange? focus;
  final bool followFocus;

  /// Used when there are no explicit annotation spans. Clip the range to the
  /// visible window before allocating marked text for very long chapters.
  final TextStyle? focusStyle;
  final ValueChanged<TextRange>? onAnnotate;
  final ValueChanged<String>? onTranslate;
  final ValueChanged<int>? onTapOffset;

  static final _letter = RegExp(r'[\p{L}\u200e\u200f]', unicode: true);

  /// Measure and display every page with one base direction. Leave navigation
  /// in the interface direction and preserve the original selection offsets.
  TextDirection directionOf(BuildContext context) {
    final chapter = _source?.text ?? text;
    final sample = chapter.length > 512 ? chapter.substring(0, 512) : chapter;
    final letter = _letter.firstMatch(sample)?[0];
    return switch (letter) {
      null => Directionality.of(context),
      '\u200e' => TextDirection.ltr,
      '\u200f' => TextDirection.rtl,
      _ => context.labelDirection(letter),
    };
  }

  /// A page uses chapter-relative UTF-16 offsets, including for note creation.
  /// The terminal line break belongs to this page but must not add an extra
  /// empty visual line below the bottom margin.
  ChapterBody window(TextRange range) => _window(range, 0, 0);

  /// Use one cursor across pages or sections between inline illustrations.
  /// An annotation crossing a break is still needed in the next window.
  ChapterBody Function(TextRange) sequentialWindows() {
    final marks = spans;
    if (marks == null) return window;
    var index = 0, offset = 0;
    return (range) {
      if (range.start == 0) {
        index = 0;
        offset = 0;
      }
      // A page turn may also build the previous neighbor.
      while (index > 0 && offset > range.start) {
        index--;
        offset -= marks[index].text?.length ?? 0;
      }
      while (index < marks.length) {
        final limit = offset + (marks[index].text?.length ?? 0);
        if (limit > range.start) break;
        offset = limit;
        index++;
      }
      return _window(range, index, offset);
    };
  }

  ChapterBody _window(TextRange range, int firstSpan, int firstOffset) {
    final start = range.start;
    var end = range.end;
    if (end > start && text.codeUnitAt(end - 1) == 10) {
      end--;
      if (end > start && text.codeUnitAt(end - 1) == 13) end--;
    }
    List<TextSpan>? pieces;
    if (spans case final marks?) {
      pieces = <TextSpan>[];
      var offset = firstOffset;
      for (var i = firstSpan; i < marks.length; i++) {
        final span = marks[i];
        final value = span.text ?? '';
        final limit = offset + value.length;
        if (offset < end && limit > start) {
          pieces.add(
            TextSpan(
              style: span.style,
              text: value.substring(
                (start - offset).clamp(0, value.length),
                (end - offset).clamp(0, value.length),
              ),
            ),
          );
        }
        offset = limit;
        if (offset >= end) break;
      }
    }
    final target = focus;
    final annotate = onAnnotate;
    final tap = onTapOffset;
    return ChapterBody(
      text: text.substring(start, end),
      source: (
        text: _source?.text ?? text,
        offset: (_source?.offset ?? 0) + start,
      ),
      spans: pieces,
      focusStyle: focusStyle,
      followFocus: followFocus,
      focus: target != null && target.start < end && target.end > start
          ? TextRange(
              start: target.start.clamp(start, end) - start,
              end: target.end.clamp(start, end) - start,
            )
          : null,
      onTranslate: onTranslate,
      onTapOffset: tap == null ? null : (offset) => tap(offset + start),
      onAnnotate: annotate == null
          ? null
          : (selection) {
              if (selection.isValid &&
                  selection.isNormalized &&
                  selection.end <= end - start) {
                annotate(
                  TextRange(
                    start: selection.start + start,
                    end: selection.end + start,
                  ),
                );
              }
            },
    );
  }

  TextRange? get _validFocus {
    final target = focus;
    if (target == null ||
        !target.isValid ||
        !target.isNormalized ||
        target.isCollapsed ||
        target.end > text.length) {
      return null;
    }
    return target;
  }

  List<TextSpan>? get _visibleMarks {
    if (spans != null || focusStyle == null) return spans;
    final target = _validFocus;
    if (target == null) return null;
    return [
      if (target.start > 0) TextSpan(text: text.substring(0, target.start)),
      TextSpan(text: target.textInside(text), style: focusStyle),
      if (target.end < text.length) TextSpan(text: text.substring(target.end)),
    ];
  }

  static double spacingOf(BuildContext context) =>
      ReadingScope.maybeOf(context)?.paragraphSpace ?? 0;

  static bool bionicOf(BuildContext context) =>
      ReadingScope.maybeOf(context)?.readerOptions.bionic ?? false;

  /// Intersect note and narration spans with word weights in a single pass.
  /// Neither whitespace nor text offsets are changed by the presentation.
  static List<TextSpan>? _emphasize(
    String text,
    List<TextSpan>? marks,
    ({String text, int offset})? source,
  ) {
    final start = source?.offset ?? 0;
    final words = wordEmphasis(
      source?.text ?? text,
      start: start,
      end: start + text.length,
    );
    if (words.isEmpty) return marks;
    final output = <TextSpan>[];
    var index = 0;
    var position = 0;
    for (final span in marks ?? [TextSpan(text: text)]) {
      final value = span.text ?? '';
      final end = position + value.length;
      if (end > text.length) return marks;
      // Thousands of runs can share the same two immutable weight variants.
      // Start a new pair at each annotation or narration style boundary.
      final base = span.style ?? const TextStyle();
      late final strong = base.copyWith(fontWeight: FontWeight.w600);
      late final light = base.copyWith(fontWeight: FontWeight.w300);
      while (position < end) {
        while (index < words.length && words[index].end <= position) {
          index++;
        }
        final run = index < words.length ? words[index] : null;
        int boundary = end;
        var style = span.style;
        if (run != null) {
          if (run.start > position) {
            boundary = run.start.clamp(position, end);
          } else {
            boundary = run.end.clamp(position, end);
            style = run.strong ? strong : light;
          }
        }
        output.add(
          TextSpan(text: text.substring(position, boundary), style: style),
        );
        position = boundary;
      }
    }
    return position == text.length ? output : marks;
  }

  /// Space existing paragraphs without inserting selectable padding characters.
  /// Pagination and the editable renderer must shape identical spans.
  static List<TextSpan>? layoutSpans(
    String text,
    TextStyle style,
    TextScaler scaler,
    double spacing, {
    List<TextSpan>? marks,
    bool bionic = false,
    ({String text, int offset})? source,
  }) {
    final original = marks;
    if (bionic) marks = _emphasize(text, marks, source);
    if (spacing <= 0 || !text.contains('\n')) return marks;
    final weighted = !identical(marks, original);
    final height =
        (style.height ?? 1) + spacing / scaler.scale(style.fontSize ?? 14);
    final pieces = <TextSpan>[];
    var offset = 0;
    for (final span in marks ?? [TextSpan(text: text)]) {
      final value = span.text ?? '';
      late final lead = (span.style ?? const TextStyle()).copyWith(
        height: height,
      );
      var from = 0;
      while (from < value.length) {
        final at = offset + from;
        if (at > 0 &&
            text.codeUnitAt(at - 1) == 10 &&
            text.codeUnitAt(at) != 10 &&
            text.codeUnitAt(at) != 13) {
          // A newline itself has no font metrics. Use the first complete
          // grapheme on the next line to reserve its extra leading.
          final grapheme = CharacterRange.at(value, from, from + 1);
          final end = value.length - grapheme.stringAfterLength;
          pieces.add(TextSpan(text: value.substring(from, end), style: lead));
          from = end;
        }
        final newline = value.indexOf('\n', from);
        final end = newline < 0 ? value.length : newline + 1;
        if (end > from) {
          pieces.add(
            weighted && from == 0 && end == value.length
                ? span
                : TextSpan(text: value.substring(from, end), style: span.style),
          );
        }
        from = end;
        if (pieces.length > 16384) return marks;
      }
      offset += value.length;
    }
    return pieces;
  }

  static TextStyle styleOf(BuildContext context) {
    final style =
        ReadingScope.maybeOf(context)?.prose ??
        Theme.of(context).textTheme.bodyLarge;
    return DefaultTextStyle.of(context).style.merge(style);
  }

  static TextAlign alignmentOf(BuildContext context) =>
      switch (ReadingScope.maybeOf(context)?.readerOptions.alignment) {
        ProseAlignment.left => TextAlign.left,
        ProseAlignment.center => TextAlign.center,
        ProseAlignment.right => TextAlign.right,
        ProseAlignment.justify => TextAlign.justify,
        null => TextAlign.start,
      };

  @override
  State<ChapterBody> createState() => _ChapterBodyState();
}

// Keep independent shaping runs bounded without estimating any scroll extent.
// A block ends at a real paragraph break. The next span already contains the
// complete raised first grapheme, as in the single-editable layout.
List<TextSpan>? _paragraphBlocks(
  List<TextSpan> spans,
  String text,
  ParagraphIndent indent,
) {
  final units = text.length;
  // Keep short chapters on their existing path. Smaller retained blocks let
  // the viewport skip more offscreen text without increasing the layer cap.
  const minimum = 2048;
  const maxBlocks = 16;
  if (units < 8192 || spans.length < 64) return null;
  final target = ((units + maxBlocks - 1) ~/ maxBlocks).clamp(minimum, units);
  final blocks = <TextSpan>[];
  int start = 0, blockStart = 0, paddedUnits = 0, earliest = target;
  for (int i = 0; i + 1 < spans.length; i++) {
    final piece = spans[i].text!;
    paddedUnits += piece.length;
    // Padding only increases the displayed length. Skip the offset lookup
    // for short prefixes and every span that cannot end a block.
    if (paddedUnits < earliest ||
        piece.length < 2 ||
        !piece.endsWith('\n') ||
        piece.endsWith('\r\n') ||
        spans[i + 1].text!.startsWith('\n')) {
      continue;
    }
    final used = indent.active ? indent.original(paddedUnits) : paddedUnits;
    if (units - used < minimum ~/ 2) break;
    if (used - blockStart < target) continue;
    // Removing the LF can move punctuation in either neighboring bidi run.
    // Inspect only candidate boundaries, with a bounded temporary substring.
    final before = text.lastIndexOf('\n', used - 2) + 1;
    final next = text.indexOf('\n', used);
    final after = next < 0 ? units : next;
    if (after - before > target ||
        !AppStrings.canSeparateParagraphs(text.substring(before, after))) {
      continue;
    }
    // A terminal LF would create an empty extra line in this block.
    final children = spans.sublist(start, i)
      ..add(
        TextSpan(
          text: piece.substring(0, piece.length - 1),
          style: spans[i].style,
        ),
      );
    blocks.add(TextSpan(children: children));
    start = i + 1;
    blockStart = used;
    earliest = paddedUnits + target;
  }
  if (blocks.isEmpty) return null;
  blocks.add(TextSpan(children: spans.sublist(start)));
  return blocks;
}

/// Retain Column's exact layout, including the full height before restore.
/// Only the bounded, non-selectable paragraph groups use this paint path.
class _ParagraphColumn extends Column {
  const _ParagraphColumn({
    required super.crossAxisAlignment,
    required super.children,
  });

  @override
  RenderFlex createRenderObject(BuildContext context) => _ParagraphFlex(
    crossAxisAlignment: crossAxisAlignment,
    textDirection: Directionality.of(context),
  );
}

class _ParagraphFlex extends RenderFlex {
  _ParagraphFlex({
    required super.crossAxisAlignment,
    required super.textDirection,
  }) : super(direction: Axis.vertical);

  @override
  void defaultPaint(PaintingContext context, Offset offset) {
    // The scroll view moves this column as one box. A normal flex would
    // record every block on entry and append every retained layer per tick.
    // Read the conservative clip once, before paintChild can change canvases.
    final clip = context.canvas.getLocalClipBounds().shift(-offset);
    var block = firstChild;
    while (block != null) {
      final data = block.parentData! as FlexParentData;
      if (clip.overlaps(block.paintBounds.shift(data.offset))) {
        context.paintChild(block, offset + data.offset);
      }
      block = data.nextSibling;
    }
  }
}

/// Indent only real paragraph starts, including when a page begins mid-line.
/// All persisted and externally visible ranges stay in original UTF-16 units.
class ParagraphIndent {
  ParagraphIndent(this.text, int amount, ({String text, int offset})? source)
    : padding = ' ' * (amount.clamp(0, 100) ~/ 2) {
    if (padding.isEmpty) return;
    var start = 0;
    final first =
        source == null ||
        source.offset == 0 ||
        source.text.codeUnitAt(source.offset - 1) == 10;
    while (start < text.length) {
      final unit = text.codeUnitAt(start);
      if ((start > 0 || first) && unit != 10 && unit != 13) {
        _starts.add(start);
        // Keep the continuous reader bounded on adversarial one-letter lines.
        if (_starts.length > 16384) {
          _starts.clear();
          return;
        }
      }
      final newline = text.indexOf('\n', start);
      if (newline < 0) break;
      start = newline + 1;
    }
  }

  final String text;
  final String padding;
  final _starts = <int>[];
  bool get active => _starts.isNotEmpty;

  int _count(int position, {required bool padded}) {
    var lo = 0, hi = _starts.length;
    while (lo < hi) {
      final i = (lo + hi) ~/ 2;
      if (_starts[i] + (padded ? i * padding.length : 0) <= position) {
        lo = i + 1;
      } else {
        hi = i;
      }
    }
    return lo;
  }

  int display(int offset) =>
      offset + padding.length * _count(offset, padded: false);

  int original(int position) {
    final n = _count(position, padded: true);
    return (position - n * padding.length).clamp(
      n == 0 ? 0 : _starts[n - 1],
      text.length,
    );
  }

  List<TextSpan>? apply(List<TextSpan>? spans) {
    if (!active) return spans;
    final result = <TextSpan>[];
    var offset = 0, next = 0;
    final prefix = TextSpan(text: padding);
    for (final span in spans ?? [TextSpan(text: text)]) {
      final value = span.text ?? '';
      final end = offset + value.length;
      var from = 0;
      while (next < _starts.length && _starts[next] < end) {
        final split = _starts[next++] - offset;
        if (split > from) {
          result.add(
            TextSpan(text: value.substring(from, split), style: span.style),
          );
        }
        result.add(prefix);
        from = split;
      }
      result.add(
        from == 0
            ? span
            : TextSpan(text: value.substring(from), style: span.style),
      );
      offset = end;
    }
    return result;
  }
}

class _ChapterBodyState extends State<ChapterBody> {
  late ParagraphIndent _indent;
  String? _indentText;
  int? _indentAmount, _indentOffset;
  bool? _firstIndented;
  TextSelection? _selection;
  Record? _layout;
  Widget? _rendered;
  bool _revealQueued = false;

  TextRange _range(TextSelection selection) => TextRange(
    start: _indent.original(selection.start),
    end: _indent.original(selection.end),
  );

  void _copy(TextRange range) {
    if (!range.isCollapsed) copyText(context, range.textInside(widget.text));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addSemanticsEnabledListener(_semanticsChanged);
    _reveal();
  }

  // A screen reader can attach independently of accessibleNavigation.
  void _semanticsChanged() => setState(() {});

  @override
  void dispose() {
    WidgetsBinding.instance.removeSemanticsEnabledListener(_semanticsChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(ChapterBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.followFocus != widget.followFocus ||
        oldWidget.focus != widget.focus ||
        oldWidget.text != widget.text) {
      _reveal();
    }
  }

  Offset? _down;
  RenderEditable? _editable(RenderObject root) {
    RenderEditable? editable;
    void visit(RenderObject child) {
      if (child is RenderEditable) {
        editable = child;
      } else if (editable == null) {
        child.visitChildren(visit);
      }
    }

    root.visitChildren(visit);

    return editable;
  }

  void _tap() {
    final point = _down;
    _down = null;
    final root = context.findRenderObject();
    if (root == null || point == null) return;
    final field = _editable(root);
    if (field == null || !field.hasSize) return;
    final offset = field.getPositionForPoint(point).offset;
    widget.onTapOffset?.call(_indent.original(offset));
  }

  void _reveal() {
    if (_revealQueued || !widget.followFocus || widget._validFocus == null) {
      return;
    }
    _revealQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealQueued = false;
      if (!mounted || !widget.followFocus) return;
      final focus = widget._validFocus;
      if (focus == null) return;
      final root = context.findRenderObject();
      final position = Scrollable.maybeOf(
        context,
        axis: Axis.vertical,
      )?.position;
      if (root == null || position == null || !position.hasContentDimensions) {
        return;
      }
      final viewport = RenderAbstractViewport.maybeOf(root);
      if (viewport == null) return;
      // SelectableText owns the RenderEditable. Its caret geometry accounts
      // for font fallback, soft wrapping, text scaling and bidirectional text.
      final render = _editable(root);
      if (render == null || !render.hasSize) return;
      final rect = render.getLocalRectForCaret(
        TextPosition(offset: _indent.display(focus.start)),
      );
      final offset = viewport
          .getOffsetToReveal(render, .25, rect: rect, axis: Axis.vertical)
          .offset;
      if (offset.isFinite) {
        final target = offset
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
        // Consecutive words often share a line. Even a zero-distance jump
        // would interrupt the scroll position's current activity.
        if (target != position.pixels) position.jumpTo(target);
      }
    });
  }

  Widget _menu(BuildContext context, EditableTextState state) {
    final annotate = widget.onAnnotate;
    final raw = state.textEditingValue.selection;
    final selection = _range(raw);
    if ((!_indent.active && annotate == null) ||
        !raw.isValid ||
        raw.isCollapsed) {
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: state,
      );
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        for (final item in state.contextMenuButtonItems)
          if (_indent.active && item.type == ContextMenuButtonType.copy)
            ContextMenuButtonItem(
              type: ContextMenuButtonType.copy,
              onPressed: () {
                state.hideToolbar();
                _copy(selection);
              },
            )
          else
            item,
        if (!selection.isCollapsed &&
            widget.onTranslate != null &&
            ReadingScope.maybeOf(this.context)
                    ?.readerOptions
                    .paragraphTranslation ==
                true &&
            selection.end <= widget.text.length)
          ContextMenuButtonItem(
            label: context.l10n.translate,
            onPressed: () {
              state.hideToolbar();
              final source = widget._source;
              final text = source?.text ?? widget.text;
              final offset = source?.offset ?? 0;
              final start = selection.start + offset;
              final end = selection.end + offset;
              final left = start == 0 ? -1 : text.lastIndexOf('\n', start - 1);
              final right = text.indexOf('\n', end - 1);
              // A long press selects one word. Expand to its original
              // paragraph across page boundaries only for this action.
              final stop = right < 0 ? text.length : right;
              final passage = stop - left > 4096
                  ? text.substring(start, end)
                  : text.substring(left + 1, stop);
              widget.onTranslate?.call(passage.trim());
            },
          ),
        if (annotate != null && !selection.isCollapsed)
          ContextMenuButtonItem(
            label: context.l10n.noteAdd,
            onPressed: () {
              state.hideToolbar();
              annotate(TextRange(start: selection.start, end: selection.end));
            },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ReadingScope.maybeOf(context);
    final base = ChapterBody.styleOf(context);
    final style = settings?.withReaderShadow(base) ?? base;
    final alignment = ChapterBody.alignmentOf(context);
    final direction = widget.directionOf(context);
    // The listening player uses SelectableText's gesture recognizer for
    // exact offset seeking and keeps its own long-press selection behavior.
    final options = settings?.readerOptions;
    final selectable =
        widget.onTapOffset != null || (options?.selectable ?? true);
    final bionic = options?.bionic ?? false;
    final source = widget._source;
    final amount = options?.paragraphIndent ?? 0;
    final first =
        source == null ||
        source.offset == 0 ||
        source.text.codeUnitAt(source.offset - 1) == 10;
    if (_indentText != widget.text ||
        _indentAmount != amount ||
        _indentOffset != source?.offset ||
        _firstIndented != first) {
      _selection = null;
      _indentText = widget.text;
      _indentAmount = amount;
      _indentOffset = source?.offset;
      _firstIndented = first;
      _indent = ParagraphIndent(widget.text, amount, source);
    }
    final scaler = MediaQuery.textScalerOf(context);
    final spacing = settings?.paragraphSpace ?? 0.0;
    final defaults = DefaultTextStyle.of(context);
    final heights =
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context);
    final canGroup =
        !selectable &&
        !bionic &&
        options?.mode == ReadingMode.continuous &&
        widget.spans == null &&
        widget.focus == null &&
        source == null &&
        defaults.maxLines == null &&
        defaults.textWidthBasis == TextWidthBasis.parent &&
        heights?.applyHeightToFirstAscent != false &&
        heights?.applyHeightToLastDescent != false &&
        direction == TextDirection.ltr &&
        Directionality.of(context) == TextDirection.ltr &&
        !WidgetsBinding.instance.semanticsEnabled &&
        !MediaQuery.accessibleNavigationOf(context);
    // ReadingScope also notifies on unrelated controls. Reuse just the
    // mounted editor when its text, marks, geometry and gestures are the same.
    // Selection actions and taps read the current callbacks from widget.
    final paintedFocus = widget.spans == null && widget.focusStyle != null
        ? widget._validFocus
        : null;
    final layout = (
      indent: _indent, // Replaced above on text, window or padding changes.
      style: style,
      direction: direction,
      alignment: alignment,
      scaler: scaler,
      spacing: spacing,
      bionic: bionic,
      wordContext: bionic ? source?.text : null,
      spans: widget.spans,
      focus: paintedFocus,
      focusStyle: paintedFocus == null ? null : widget.focusStyle,
      selectable: selectable,
      seek: widget.onTapOffset != null,
      grouped: canGroup,
    );
    final rendered = _rendered;
    if (rendered != null && layout == _layout) return rendered;

    final spans = _indent.apply(
      ChapterBody.layoutSpans(
        widget.text,
        base,
        scaler,
        spacing,
        marks: widget._visibleMarks,
        bionic: bionic,
        source: source,
      ),
    );
    final blocks = spans != null && canGroup
        ? _paragraphBlocks(spans, widget.text, _indent)
        : null;

    Widget prose(List<TextSpan> parts) {
      // Match the inherited strut and wrapping of the single SelectableText.
      // Its RenderEditable reserves a 2 dp caret and 1 dp gap even when idle.
      final strut = StrutStyle.fromTextStyle(style);
      return SelectionContainer.disabled(
        child: Padding(
          padding: const EdgeInsets.only(right: 3),
          child: _ParagraphColumn(
            // The outer Align centers the editor at the longest line's width
            // when nothing wraps. Keep the groups in that same natural width.
            crossAxisAlignment: switch (alignment) {
              TextAlign.center => CrossAxisAlignment.center,
              TextAlign.right || TextAlign.end => CrossAxisAlignment.end,
              _ => CrossAxisAlignment.start,
            },
            children: [
              for (final part in parts)
                RepaintBoundary(
                  child: Text.rich(
                    part,
                    style: style,
                    textDirection: direction,
                    strutStyle: strut,
                    textAlign: alignment,
                    softWrap: true,
                    overflow: TextOverflow.clip,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final child = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: spans == null
            ? SelectableText(
                widget.text,
                style: style,
                textDirection: direction,
                textAlign: alignment,
                enableInteractiveSelection: selectable,
                onTap: widget.onTapOffset == null ? null : _tap,
                contextMenuBuilder: _menu,
              )
            : blocks != null
            ? prose(blocks)
            : SelectableText.rich(
                TextSpan(children: spans),
                onSelectionChanged: (range, _) => _selection = range,
                style: style,
                textDirection: direction,
                textAlign: alignment,
                enableInteractiveSelection: selectable,
                onTap: widget.onTapOffset == null ? null : _tap,
                contextMenuBuilder: _menu,
              ),
      ),
    );
    final content = _indent.active && selectable
        ? Actions(
            actions: {
              CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
                onInvoke: (_) {
                  final selection = _selection;
                  if (selection != null && selection.isValid) {
                    _copy(_range(selection));
                  }
                  return null;
                },
              ),
            },
            child: child,
          )
        : child;
    final result = widget.onTapOffset == null
        ? content
        : Listener(
            onPointerDown: (event) => _down = event.position,
            child: content,
          );
    _layout = layout;
    _rendered = result;
    return result;
  }
}
