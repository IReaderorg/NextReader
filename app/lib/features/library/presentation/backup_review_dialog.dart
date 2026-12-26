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
      TextButton(
        onPressed: () {
          if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
        },
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: () {
          if (ModalRoute.isCurrentOf(context) == true) widget.onAccept();
        },
        child: Text(widget.action),
      ),
    ],
  );
}
