part of 'notebook.dart';

/// Each excerpt owns its disclosure. Expanding one does not rebuild the
/// result list or change the text used to resolve the underlying passage.
class _ResultPreview extends StatefulWidget {
  const _ResultPreview(this.text, {this.lines = 4, this.note = false});

  final String text;
  final int lines;
  final bool note;

  @override
  State<_ResultPreview> createState() => _ResultPreviewState();
}

class _ResultPreviewState extends State<_ResultPreview> {
  bool _expanded = false;

  @override
  void didUpdateWidget(_ResultPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) _expanded = false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final direction = context.labelDirection(widget.text);
      final style = DefaultTextStyle.of(context).style;
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        textDirection: direction,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: widget.lines,
        ellipsis: '…',
      )..layout(maxWidth: constraints.maxWidth);
      final truncated = painter.didExceedMaxLines;
      painter.dispose();
      if (!truncated) return Text(widget.text, textDirection: direction);
      final s = context.l10n;
      final expand = widget.note
          ? s.readingFlowShowNote
          : s.languageFlowShowPassage;
      final collapse = widget.note
          ? s.readingFlowHideNote
          : s.languageFlowHidePassage;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.text,
            textDirection: direction,
            maxLines: _expanded ? null : widget.lines,
            overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
          ),
          Semantics(
            expanded: _expanded,
            child: TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(_expanded ? collapse : expand),
            ),
          ),
        ],
      );
    },
  );
}
