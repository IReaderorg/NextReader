import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Keep the decision visible while long reports and large headings scroll.
class BackupReviewDialog extends StatelessWidget {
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
  Widget build(BuildContext context) => AlertDialog(
    semanticLabel: title,
    insetPadding: MediaQuery.sizeOf(context).width < 360
        ? const EdgeInsets.all(Space.lg)
        : null,
    content: SizedBox(
      width: 464,
      child: ListView.builder(
        primary: false,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: itemCount + 1,
        itemBuilder: (context, index) {
          if (index > 0) return itemBuilder(context, index - 1);
          return Semantics(
            header: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: Space.lg),
              child: Text(title, style: Theme.of(context).textTheme.headlineSmall),
            ),
          );
        },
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
          if (ModalRoute.isCurrentOf(context) == true) onAccept();
        },
        child: Text(action),
      ),
    ],
  );
}
