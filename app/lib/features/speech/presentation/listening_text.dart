import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../reader/domain/reader_options.dart';
import '../../reader/presentation/paged_chapter.dart';
import '../domain/passage.dart';
import '../domain/listening_style.dart';

/// Renders the same chapter text and offsets as the reader. Native callbacks
/// can arrive for every word. Rebuild the selectable text only on range changes.
class ListeningText extends StatefulWidget {
  const ListeningText({
    super.key,
    required this.passages,
    required this.offset,
    required this.focus,
    required this.highlight,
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
  final SpokenRange? focus;
  final ReadingPreferences settings;
  final ListeningStyle style;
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _body = null;
  }

  @override
  void didUpdateWidget(ListeningText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focus != oldWidget.focus ||
        widget.passages != oldWidget.passages ||
        widget.style != oldWidget.style ||
        widget.highlight != oldWidget.highlight) {
      _body = null;
    }
  }

  ChapterBody _content(BuildContext context) {
    final text = widget.passages.text;
    final range = widget.focus;
    final colors = Theme.of(context).colorScheme;
    final mark = TextStyle(
      color: widget.style.custom
          ? Color(widget.style.current)
          : colors.onPrimaryContainer,
      backgroundColor: widget.style.custom
          ? Color(widget.style.mark)
          : colors.primaryContainer,
    );
    return ChapterBody(
      text: text,
      focus: range == null
          ? null
          : TextRange(start: range.start, end: range.end),
      spans: range == null || !widget.highlight
          ? null
          : [
              if (range.start > 0)
                TextSpan(text: text.substring(0, range.start)),
              TextSpan(
                text: text.substring(range.start, range.end),
                style: mark,
              ),
              if (range.end < text.length)
                TextSpan(text: text.substring(range.end)),
            ],
      onTapOffset: (offset) {
        if (widget.fullscreen) return;
        final target = widget.passages.at(offset.clamp(0, text.length - 1));
        if (target != null) widget.onSeek(target.start);
      },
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
    final style = Theme.of(context).textTheme;
    final number = widget.passages.progress(widget.offset);
    final fraction = (widget.offset / text.length).clamp(0.0, 1.0);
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
        : SingleChildScrollView(padding: padding, child: body);
    return ReaderPaper(
      settings: settings,
      child: SafeArea(
        top: widget.fullscreen,
        bottom: widget.fullscreen,
        child: Column(
          children: [
            Expanded(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (e) => _down = e.position,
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
            if (!widget.fullscreen)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${labels.formatNumber(number.current)}/${labels.formatNumber(number.total)}',
                      style: style.labelSmall,
                    ),
                    if (widget.translated) ...[
                      const SizedBox(width: Space.sm),
                      Icon(
                        Icons.translate_rounded,
                        size: 14,
                        semanticLabel: labels.translated,
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
