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
  static final _defaultView = ShelfView();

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
    this.style,
    this.coverRatio,
    this.sourceName,
    this.selecting = false,
  });
  final Book book;
  final LibraryRepository library;
  final ShelfLayout layout;
  final VoidCallback open, resume, onLongPress;
  final bool selected, selecting;
  final ShelfView? view;
  final LibraryStyle? style;
  final double? coverRatio;
  final String? sourceName;

  @override
  Widget build(BuildContext context) {
    final list = layout == ShelfLayout.list;
    final options = view ?? _defaultView;
    final showShortcut =
        !selecting &&
        !selected &&
        (style == null || book.count > 0) &&
        options.show(ShelfDisplay.shortcut);
    final details = style == null
        ? book.author
        : [
            if (style!.metadata && book.author.trim().isNotEmpty) book.author,
            if (style!.source && sourceName != null) sourceName!,
          ].join(' · ');

    Widget tile(FocusNode row) => BookTile(
      focusNode: row,
      title: book.title,
      author: style == null && layout == ShelfLayout.compact ? '' : details,
      layout: layout,
      coverRatio: coverRatio,
      progress: style?.progress == true && book.started && book.count > 0
          ? book.fraction
          : null,
      cover: BookCover.inTile(
        book: book,
        library: library,
        missingLabel: layout == ShelfLayout.cover
            ? BookCaption(title: book.title, author: details, overlay: true)
            : null,
      ),
      badges: style?.metadata == false
          ? null
          : _BookBadges(
              book,
              options,
              inline: list,
              showSource: style?.source ?? true,
            ),
      trailing: showShortcut ? _ResumeButton(book.title, resume) : null,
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
  const _ResumeButton(this.title, this.onPressed);
  final String title;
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
      label: title,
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
  const _BookBadges(
    this.book,
    this.options, {
    this.inline = false,
    this.showSource = true,
  });
  final ShelfView options;
  final Book book;
  final bool inline, showSource;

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
        padding: EdgeInsets.symmetric(horizontal: inline ? 7 : 4, vertical: 2),
        child: Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: tinted ? fill : foreground,
          ),
          maxLines: inline ? null : 1,
          overflow: inline ? TextOverflow.visible : TextOverflow.ellipsis,
        ),
      ),
    );

    Widget count(String name, int value, Color fill, Color foreground) {
      final number = strings.formatNumber(value);
      final label = strings.shelfBadge(name, number);
      final item = badge(
        inline ? label : number,
        fill,
        foreground,
        label: label,
        tinted: inline,
      );
      // A three-column phone can leave just 48 dp beside the shortcut.
      // Preserve every digit, including locale-specific grouping separators.
      if (inline || value < 1000) return item;
      return FittedBox(fit: BoxFit.scaleDown, child: item);
    }

    final unread = book.unread ?? book.count;
    final available = book.downloaded ?? book.count;
    final language = book.sourceLanguage;
    Widget marker(IconData icon, String label, Color color) => DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: .94),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Icon(icon, size: 18, color: color, semanticLabel: label),
      ),
    );

    final items = <Widget>[
      if (book.pinned)
        marker(Icons.push_pin, strings.organizePinned, colors.primary),
      if (options.show(ShelfDisplay.total))
        count(
          strings.totalChapters,
          book.count,
          inline ? colors.primary : colors.inverseSurface,
          inline ? colors.onPrimary : colors.onInverseSurface,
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
      if (showSource && book.isLocal && options.show(ShelfDisplay.local))
        inline
            ? badge(strings.bookLocal, colors.secondary, colors.onSecondary)
            : marker(Icons.folder_rounded, strings.bookLocal, colors.secondary),
      if (book.archived)
        inline
            ? badge(strings.organizeArchived, colors.error, colors.onError)
            : marker(
                Icons.archive_rounded,
                strings.organizeArchived,
                colors.error,
              ),
      if (showSource &&
          language != null &&
          language.isNotEmpty &&
          options.show(ShelfDisplay.language))
        badge(
          language,
          colors.surfaceContainerHighest,
          colors.onSurfaceVariant,
          label: strings.sourceReportLanguage(language),
        ),
      if (book.favorite)
        marker(Icons.favorite_rounded, strings.favorite, colors.primary),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    final badges = Wrap(
      spacing: inline ? Space.xs : 2,
      runSpacing: inline ? Space.xs : 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: items,
    );
    // Let ordinary rows wrap at their natural size. Only dense overlays need
    // a bounded fit to keep the caption clear on the smallest covers.
    if (inline || items.length < 3) return badges;
    final dense = items.length > 3;
    if (!dense && MediaQuery.textScalerOf(context).scale(11) <= 14) {
      return badges;
    }
    return LayoutBuilder(
      builder: (context, box) => FittedBox(
        alignment: AlignmentDirectional.topStart,
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: dense && box.maxWidth < 80 ? 80 : box.maxWidth,
          child: badges,
        ),
      ),
    );
  }
}
