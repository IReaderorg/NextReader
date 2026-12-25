import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/shelf/shelf_mutations.dart';

/// Constructed only by the open overflow menu. Both rows share one read.
class BookOrganizationMenu extends PopupMenuEntry<String> {
  const BookOrganizationMenu({
    super.key,
    required this.organizer,
    required this.bookId,
  });

  final BookOrganizer organizer;
  final int bookId;

  @override
  double get height => 2 * kMinInteractiveDimension;

  @override
  bool represents(String? value) =>
      const {'archive', 'unarchive', 'pin', 'unpin'}.contains(value);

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
          return SizedBox(
            height: widget.height,
            child: Center(
              child: Text(result.hasError ? s.shelfLoadFailed : s.loading),
            ),
          );
        }
        PopupMenuItem<String> item(String value, String title, IconData icon) =>
            PopupMenuItem<String>(
              value: value,
              child: Row(
                children: [
                  Icon(icon, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(title)),
                ],
              ),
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
