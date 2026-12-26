import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/shelf/shelf_mutations.dart';

/// Constructed only when the actions sheet opens. Both rows share one read.
class BookOrganizationMenu extends StatefulWidget {
  const BookOrganizationMenu({
    super.key,
    required this.organizer,
    required this.bookId,
  });

  final BookOrganizer organizer;
  final int bookId;

  @override
  State<BookOrganizationMenu> createState() => _BookOrganizationMenuState();
}

class _BookOrganizationMenuState extends State<BookOrganizationMenu> {
  late final _state = widget.organizer.bookOrganization(widget.bookId);

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return FutureBuilder(
      future: _state,
      builder: (context, result) {
        final data = result.data;
        if (data == null) {
          return ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: 2 * kMinInteractiveDimension,
            ),
            child: Center(
              child: Text(result.hasError ? s.shelfLoadFailed : s.loading),
            ),
          );
        }
        Widget item(String value, String title, IconData icon) => ListTile(
          leading: Icon(icon),
          title: Text(title),
          onTap: () => Navigator.pop(context, value),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (data.archived)
              item('unarchive', s.organizeUnarchive, Icons.unarchive_outlined)
            else
              item('archive', s.organizeArchive, Icons.archive_outlined),
            if (data.pinned)
              item('unpin', s.organizeUnpin, Icons.push_pin_outlined)
            else
              item('pin', s.organizePin, Icons.push_pin_rounded),
          ],
        );
      },
    );
  }
}
