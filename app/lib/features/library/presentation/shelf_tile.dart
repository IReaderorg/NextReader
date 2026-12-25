import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../../l10n/app_strings.dart';
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_view.dart';
import '../domain/library.dart';
import 'book_cover.dart';
import 'book_tile.dart';
import 'selection_shortcut.dart';

class ShelfTile extends StatelessWidget {
  const ShelfTile({
    super.key,
    required this.book,
    required this.library,
    required this.layout,
    required this.open,
    required this.resume,
    required this.onLongPress,
    this.selected = false,
    this.view,
    this.selecting = false,
  });
  final Book book;
  final LibraryRepository library;
  final ShelfLayout layout;
  final VoidCallback open, resume, onLongPress;
  final bool selected, selecting;
  final ShelfView? view;

  @override
  Widget build(BuildContext context) {
    final list = layout == ShelfLayout.list;
    final options = view ?? ShelfView();
    final showShortcut =
        !selecting && !selected && options.show(ShelfDisplay.shortcut);

    Widget tile(FocusNode row) => BookTile(
      focusNode: row,
      title: book.title,
      author: layout == ShelfLayout.compact ? '' : book.author,
      layout: layout,
      cover: BookCover.inTile(
        book: book,
        library: library,
        missingLabel: layout == ShelfLayout.cover
            ? BookCaption(title: book.title, author: book.author, overlay: true)
            : null,
      ),
      badges: _BookBadges(book, options, inline: list),
      trailing: showShortcut ? _ResumeButton(resume) : null,
      selected: selected,
      onTap: open,
      onLongPress: onLongPress,
    );

    return SelectionShortcut(
      selected: selected,
      onSelect: library is ShelfMutations ? onLongPress : null,
      builder: tile,
    );
  }
}

/// The shortcut has a fixed icon and target. Keep the ink above the cover
/// without an animated icon theme or a physical shape for every book.
class _ResumeButton extends StatelessWidget {
  const _ResumeButton(this.onPressed);
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final icon = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: .94),
        shape: BoxShape.circle,
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(
          Icons.import_contacts_rounded,
          color: colors.primary,
          size: 18,
        ),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      enabled: true,
      child: Tooltip(
        message: context.l10n.shelfOpenLast,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            customBorder: const StadiumBorder(),
            mouseCursor: WidgetStateMouseCursor.adaptiveClickable,
            overlayColor: IconButton.styleFrom(
              overlayColor: colors.onSurfaceVariant,
            ).overlayColor,
            highlightColor: Colors.transparent,
            splashFactory: theme.splashFactory,
            child: SizedBox.square(
              dimension: Space.target,
              child: Center(child: icon),
            ),
          ),
        ),
      ),
    );
  }
}

class _BookBadges extends StatelessWidget {
  const _BookBadges(this.book, this.options, {this.inline = false});
  final ShelfView options;
  final Book book;
  final bool inline;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    Widget badge(
      String text,
      Color fill,
      Color foreground, {
      String? label,
      bool tinted = false,
    }) => Semantics(
      label: label ?? text,
      excludeSemantics: true,
      child: Container(
        decoration: BoxDecoration(
          color: tinted ? fill.withValues(alpha: .12) : fill,
          borderRadius: BorderRadius.circular(inline ? 10 : 4),
        ),
        padding: EdgeInsets.symmetric(horizontal: inline ? 7 : 5, vertical: 2),
        child: Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: tinted ? fill : foreground,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );

    Widget count(String name, int value, Color fill, Color foreground) {
      final label = strings.shelfBadge(name, value);
      return badge(
        inline ? label : strings.formatNumber(value),
        fill,
        foreground,
        label: label,
        tinted: inline,
      );
    }

    final unread = book.unread ?? book.count;
    final available = book.downloaded ?? book.count;
    final language = book.sourceLanguage;
    final badges = Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        if (options.show(ShelfDisplay.total))
          count(
            strings.totalChapters,
            book.count,
            colors.primary,
            colors.onPrimary,
          ),
        if (options.show(ShelfDisplay.unread) && unread > 0)
          count(strings.unread, unread, colors.primary, colors.onPrimary),
        if (options.show(ShelfDisplay.read) && book.count > unread)
          count(
            strings.read,
            book.count - unread,
            colors.secondary,
            colors.onSecondary,
          ),
        if (options.show(ShelfDisplay.downloaded) && available > 0)
          count(
            strings.downloaded,
            available,
            colors.tertiary,
            colors.onTertiary,
          ),
        if (book.isLocal && options.show(ShelfDisplay.local))
          badge(strings.bookLocal, colors.secondary, colors.onSecondary),
        if (book.archived)
          badge(strings.organizeArchived, colors.error, colors.onError),
        if (language != null &&
            language.isNotEmpty &&
            options.show(ShelfDisplay.language))
          badge(
            language,
            colors.surfaceContainerHighest,
            colors.onSurfaceVariant,
            label: strings.sourceReportLanguage(language),
          ),
        if (book.favorite)
          Icon(
            Icons.favorite_rounded,
            color: colors.primary,
            size: 18,
            semanticLabel: strings.favorite,
          ),
      ],
    );
    if (!book.pinned) return badges;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface.withValues(alpha: .94),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Icon(
              Icons.push_pin,
              size: 18,
              color: colors.primary,
              semanticLabel: strings.organizePinned,
            ),
          ),
        ),
        badges,
      ],
    );
  }
}
