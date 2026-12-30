import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/download_services.dart';
import '../../downloads/presentation/download_messages.dart';
import '../domain/library.dart';

/// Only persisted books have a favorite flag. Saving a book is a separate action.
class BookFavoriteButton extends StatelessWidget {
  const BookFavoriteButton({
    super.key,
    required this.book,
    required this.onPressed,
  });

  final Book book;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labels = context.l10n;
    return IconButton(
      tooltip: book.favorite ? labels.bookUnfavorite : labels.bookFavorite,
      isSelected: book.favorite,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(Space.target),
        backgroundColor: book.favorite ? colors.primaryContainer : null,
        foregroundColor: book.favorite ? colors.onPrimaryContainer : null,
      ),
      icon: const Icon(Icons.favorite_border_rounded),
      selectedIcon: const Icon(Icons.favorite_rounded),
    );
  }
}

bool bookCatalogChanged(Book shown, Book latest) =>
    latest.id != shown.id ||
    latest.sourceId != shown.sourceId ||
    latest.fetchedAt != shown.fetchedAt ||
    latest.lastUpdated != shown.lastUpdated ||
    latest.count != shown.count ||
    latest.unread != shown.unread ||
    latest.chapter != shown.chapter ||
    latest.lastRead != shown.lastRead ||
    latest.downloaded != shown.downloaded;

/// Each screen rechecks the identity it presented against the reviewed book.
/// The repository removes that exact revision and cancels its jobs atomically.
Future<bool> removeReviewedBook(
  BuildContext context, {
  required Book book,
  required LibraryRepository library,
  required bool Function() active,
  required bool Function() current,
  required Future<Book?> Function() recheck,
  required VoidCallback onRemoved,
}) async {
  final downloads = DownloadScope.of(context);
  final remove = await library.reviewRemoval(book.id);
  if (!context.mounted || !current()) return false;
  final latest = await recheck();
  if (!context.mounted || !current()) return false;
  // A link revision alone does not cover progress or shelf edits that
  // happened before the repository captured the removal review.
  if (latest == null ||
      bookCatalogChanged(book, latest) ||
      latest.title != book.title ||
      latest.author != book.author ||
      latest.progress != book.progress ||
      latest.favorite != book.favorite ||
      latest.pinned != book.pinned ||
      latest.archived != book.archived) {
    throw BookRemovalIssue.changed;
  }
  final strings = context.l10n;
  final confirmed = await confirmReaderAction(
    context,
    strings.bookRemoveTitle,
    strings.bookRemoveBody(book.title),
    action: strings.remove,
  );
  if (!confirmed || !context.mounted || !active()) return false;
  if (!current()) throw BookRemovalIssue.changed;
  await remove();
  onRemoved();
  downloads.forget(book.id);
  // Failure to refresh the queue cannot undo an already committed removal.
  try {
    await downloads.queue.load();
  } on DownloadException catch (error) {
    if (context.mounted && active()) {
      notify(context, context.l10n.queueIssue(error.issue));
    }
  }
  return true;
}

String bookRemovalMessage(AppStrings strings, BookRemovalIssue issue) =>
    switch (issue) {
      BookRemovalIssue.changed => strings.bookRemoveChanged,
      BookRemovalIssue.limit => strings.bookRemoveLimit,
      BookRemovalIssue.unavailable => strings.shelfUpdateFailed,
    };
