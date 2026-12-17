import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import 'book_cover.dart';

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
  });
  final Book book;
  final LibraryRepository library;
  final ShelfLayout layout;
  final VoidCallback open, resume, onLongPress;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final list = layout == ShelfLayout.list;
    final shortcut = IconButton(
      tooltip: 'Open last chapter',
      onPressed: resume,
      icon: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: .95),
          shape: BoxShape.circle,
        ),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            Icons.import_contacts_rounded,
            color: colors.primary,
            size: 18,
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: layout == ShelfLayout.cover ? book.title : null,
      child: InkWell(
        onTap: open,
        onLongPress: onLongPress,
        borderRadius: Space.book,
        child: list
            ? ColoredBox(
                color: selected ? colors.primaryContainer : Colors.transparent,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8),
                  child: Row(
                    children: [
                      BookCover(book: book, library: library, width: 54),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Caption(book),
                            const SizedBox(height: 4),
                            _BookBadges(book, inline: true),
                          ],
                        ),
                      ),
                      shortcut,
                    ],
                  ),
                ),
              )
            : LayoutBuilder(
                builder: (context, box) {
                  final width = box.maxWidth;
                  final comfortable = layout == ShelfLayout.comfortable;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: width,
                        height: width * Space.coverRatio,
                        child: ClipRRect(
                          borderRadius: Space.book,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              BookCover(
                                book: book,
                                library: library,
                                width: width,
                                missingLabel: layout == ShelfLayout.cover
                                    ? _Caption(book, overlay: true)
                                    : null,
                              ),
                              if (layout == ShelfLayout.compact)
                                Align(
                                  alignment: AlignmentDirectional.bottomStart,
                                  child: _Caption(book, overlay: true),
                                ),
                              PositionedDirectional(
                                start: 6,
                                top: 6,
                                end: 44,
                                child: _BookBadges(book),
                              ),
                              Align(
                                alignment: AlignmentDirectional.topEnd,
                                child: shortcut,
                              ),
                              if (selected)
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: colors.primary.withValues(
                                      alpha: .18,
                                    ),
                                    borderRadius: Space.book,
                                    border: Border.all(
                                      width: 3,
                                      color: colors.primary,
                                    ),
                                  ),
                                  child: Center(
                                    child: CircleAvatar(
                                      backgroundColor: colors.primary,
                                      foregroundColor: colors.onPrimary,
                                      radius: 18,
                                      child: const Icon(Icons.check, size: 22),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (comfortable)
                        Padding(
                          padding: const EdgeInsets.only(
                            top: 7,
                            left: 2,
                            right: 2,
                          ),
                          child: _Caption(book),
                        ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption(this.book, {this.overlay = false});
  final Book book;
  final bool overlay;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = overlay ? Colors.white : theme.colorScheme.onSurface;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          book.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
        if (book.author.trim().isNotEmpty)
          Text(
            book.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: color.withValues(alpha: .84),
            ),
          ),
      ],
    );
    if (!overlay) return content;
    final simple = MediaQuery.disableAnimationsOf(context);
    return Container(
      width: double.infinity,
      decoration: simple
          ? const BoxDecoration(color: Colors.black)
          : const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, .45, 1],
                colors: [
                  Colors.transparent,
                  Color(0xad000000),
                  Color(0xf0000000),
                ],
              ),
            ),
      padding: EdgeInsets.fromLTRB(10, simple ? 10 : 32, 10, 10),
      child: content,
    );
  }
}

class _BookBadges extends StatelessWidget {
  const _BookBadges(this.book, {this.inline = false});
  final Book book;
  final bool inline;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget badge(String label, int value, Color fill, Color foreground) =>
        Semantics(
          label: '$label $value',
          excludeSemantics: true,
          child: Container(
            decoration: BoxDecoration(
              color: inline ? fill.withValues(alpha: .1) : fill,
              borderRadius: BorderRadius.circular(7),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              inline ? '$label $value' : '$value',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: inline ? fill : foreground,
              ),
              maxLines: 1,
            ),
          ),
        );
    final unread = book.unread ?? book.count;
    final available = book.downloaded ?? book.count;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        if (unread > 0)
          badge('Unread', unread, colors.primary, colors.onPrimary),
        if (available > 0)
          badge('Downloaded', available, colors.tertiary, colors.onTertiary),
        if (book.favorite)
          Icon(
            Icons.favorite_rounded,
            color: colors.primary,
            size: 18,
            semanticLabel: 'Favorite',
          ),
      ],
    );
  }
}
