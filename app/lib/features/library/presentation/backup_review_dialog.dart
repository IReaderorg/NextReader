import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Keep the decision visible while long reports and large headings scroll.
class BackupReviewDialog extends StatefulWidget {
  const BackupReviewDialog({
    super.key,
    required this.title,
    required this.action,
    required this.onAccept,
    required this.itemCount,
    required this.itemBuilder,
  });

  final String title;
  final String action;
  final VoidCallback onAccept;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<BackupReviewDialog> createState() => _BackupReviewDialogState();
}

class _BackupReviewDialogState extends State<BackupReviewDialog> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _decided = false;
  bool _showTop = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_positionChanged);
  }

  void _positionChanged() {
    if (!_scroll.hasClients || !_scroll.position.hasViewportDimension) return;
    final visible = _scroll.offset > _scroll.position.viewportDimension;
    if (visible != _showTop) setState(() => _showTop = visible);
  }

  void _decide(bool accept) {
    if (!mounted || _decided || ModalRoute.isCurrentOf(context) != true) return;
    _decided = true;
    if (accept) {
      widget.onAccept();
    } else {
      Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _item(BuildContext context, int index) {
    if (index > 0) return widget.itemBuilder(context, index - 1);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: Space.lg),
        child: Text(
          widget.title,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    semanticLabel: widget.title,
    insetPadding: MediaQuery.sizeOf(context).width < 360
        ? const EdgeInsets.all(Space.lg)
        : null,
    content: SizedBox(
      width: 464,
      child: PrimaryScrollController(
        controller: _scroll,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: ListView.builder(
              primary: true,
              shrinkWrap: true,
              padding: const EdgeInsetsDirectional.only(end: Space.md),
              itemCount: widget.itemCount + 1,
              itemBuilder: _item,
            ),
          ),
        ),
      ),
    ),
    actions: [
      if (widget.itemCount > 4)
        IconButton(
          tooltip: context.l10n.activityBackToTop,
          icon: const Icon(Icons.vertical_align_top_rounded),
          onPressed: _showTop ? () => _scroll.jumpTo(0) : null,
        ),
      TextButton(
        onPressed: () => _decide(false),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: () => _decide(true),
        child: Text(widget.action),
      ),
    ],
  );
}
