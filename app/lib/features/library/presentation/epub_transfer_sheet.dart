import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';

/// Formatting choices shown in the pre-export EPUB sheet.
class EpubExportOptions {
  const EpubExportOptions({
    this.includeCover = true,
    this.includeToc = true,
    this.numberedChapters = false,
    this.relaxedSpacing = false,
  });

  final bool includeCover;
  final bool includeToc;
  final bool numberedChapters;
  final bool relaxedSpacing;

  EpubExportOptions copyWith({
    bool? includeCover,
    bool? includeToc,
    bool? numberedChapters,
    bool? relaxedSpacing,
  }) => EpubExportOptions(
    includeCover: includeCover ?? this.includeCover,
    includeToc: includeToc ?? this.includeToc,
    numberedChapters: numberedChapters ?? this.numberedChapters,
    relaxedSpacing: relaxedSpacing ?? this.relaxedSpacing,
  );
}

/// Shows a structured summary for a newly imported local book (EPUB, TXT,
/// Markdown, or text-based PDF).
Future<void> showImportSummaryDialog(
  BuildContext context, {
  required Book book,
  VoidCallback? onOpen,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final chapterLabel = book.count == 1
        ? '1 chapter'
        : '${book.count} chapters';
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.library_add_check_rounded),
          SizedBox(width: Space.sm),
          Expanded(child: Text('Import summary')),
        ],
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            book.title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (book.author.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              book.author.trim(),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          SettingsGroup(
            children: [
              ListTile(
                dense: true,
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('Chapters imported'),
                trailing: Text(chapterLabel, style: theme.textTheme.labelLarge),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.image_outlined),
                title: const Text('Cover image'),
                trailing: Text(
                  book.hasCover ? 'Included' : 'Generated',
                  style: theme.textTheme.labelLarge,
                ),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.offline_pin_outlined),
                title: const Text('Availability'),
                trailing: Text(
                  'Offline ready',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (onOpen != null)
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(context);
              onOpen();
            },
            icon: const Icon(Icons.auto_stories_rounded, size: 18),
            label: const Text('Open book'),
          ),
      ],
    );
  },
);

/// Opens an interactive EPUB export pre-flight & formatting sheet.
/// Returns the chosen [EpubExportOptions] if the user confirms export, or null.
Future<EpubExportOptions?> showEpubExportSheet(
  BuildContext context, {
  required Book book,
  required int availableChapters,
}) => sheet<EpubExportOptions>(
  context,
  _EpubExportSheet(book: book, availableChapters: availableChapters),
);

class _EpubExportSheet extends StatefulWidget {
  const _EpubExportSheet({required this.book, required this.availableChapters});

  final Book book;
  final int availableChapters;

  @override
  State<_EpubExportSheet> createState() => _EpubExportSheetState();
}

class _EpubExportSheetState extends State<_EpubExportSheet> {
  late EpubExportOptions _options = EpubExportOptions(
    includeCover: widget.book.hasCover,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final missing = (widget.book.count - widget.availableChapters).clamp(
      0,
      widget.book.count,
    );
    final ready = missing == 0 && widget.book.count > 0;

    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.ios_share_rounded),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  'Export EPUB',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const CloseButton(),
            ],
          ),
          const SizedBox(height: Space.xs),
          Text(
            widget.book.title,
            style: theme.textTheme.titleMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            '${widget.availableChapters} of ${widget.book.count} ${widget.book.count == 1 ? 'chapter' : 'chapters'} offline',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: ready ? colors.primary : colors.error,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (!ready) ...[
            const SizedBox(height: Space.sm),
            Material(
              color: colors.errorContainer.withValues(alpha: .55),
              borderRadius: Space.control,
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: colors.onErrorContainer,
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        missing == 1
                            ? 'Download the remaining 1 offline chapter before exporting.'
                            : 'Download the remaining $missing offline chapters before exporting.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          SettingsGroup(
            children: [
              SwitchListTile.adaptive(
                title: const Text('Include cover image'),
                subtitle: Text(
                  widget.book.hasCover
                      ? 'Embed saved cover in EPUB package'
                      : 'No cover image attached to this book',
                ),
                value: _options.includeCover && widget.book.hasCover,
                onChanged: widget.book.hasCover
                    ? (v) => setState(
                        () => _options = _options.copyWith(includeCover: v),
                      )
                    : null,
              ),
              SwitchListTile.adaptive(
                title: const Text('Include table of contents'),
                subtitle: const Text('Generate EPUB3 nav & NCX chapter index'),
                value: _options.includeToc,
                onChanged: (v) =>
                    setState(() => _options = _options.copyWith(includeToc: v)),
              ),
              SwitchListTile.adaptive(
                title: const Text('Prefix chapter numbers'),
                subtitle: Text(
                  _options.numberedChapters
                      ? 'Numbered chapter headings'
                      : 'Keep original chapter titles',
                ),
                value: _options.numberedChapters,
                onChanged: (v) => setState(
                  () => _options = _options.copyWith(numberedChapters: v),
                ),
              ),
              SwitchListTile.adaptive(
                title: const Text('Relaxed paragraph spacing'),
                subtitle: Text(
                  _options.relaxedSpacing
                      ? 'Extra vertical spacing for long chapters'
                      : 'Standard EPUB prose spacing',
                ),
                value: _options.relaxedSpacing,
                onChanged: (v) => setState(
                  () => _options = _options.copyWith(relaxedSpacing: v),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.lg),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: ready
                    ? () => Navigator.pop(context, _options)
                    : null,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('Export EPUB'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
