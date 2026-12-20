import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_queries.dart';

/// Resolve just the requested book. A cached shelf or detail screen may
/// predate a save in another window. Keep the same guard through navigation.
Future<void> openBookById(
  BuildContext context, {
  required ShelfQueries library,
  required int id,
  required bool Function() current,
  required Future<void> Function(Book book, bool Function() current) open,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool active() =>
      context.mounted &&
      security?.sealed != true &&
      security?.coverSession == session &&
      current();

  if (!active()) return;
  late final Book book;
  try {
    if (id < 1 || id > 0xffffffff) throw const StaleShelf();
    final rows = await library.shelfPage([id]);
    if (rows.length != 1 || rows.single.id != id) throw const StaleShelf();
    book = rows.single;
  } catch (error) {
    if (context.mounted && active()) {
      final strings = context.l10n;
      notify(
        context,
        error is StaleShelf
            ? strings.shelfBookMissing(id)
            : strings.shelfLoadFailed,
      );
    }
    return;
  }
  if (active()) await open(book, active);
}
