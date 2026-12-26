import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';

String importFailureMessage(AppStrings s, Object error, {bool online = false}) {
  if (error is BookImportFailure) return importIssueMessage(s, error.issue);
  return online ? s.opdsImportFailed : s.appHomeImportFailed;
}

String importIssueMessage(AppStrings s, BookImportIssue issue) => switch (issue) {
  BookImportIssue.damagedComic => s.appHomeComicInvalid,
  BookImportIssue.comicLimit => s.appHomeComicLimit,
  BookImportIssue.unsupportedComic => s.appHomeComicFormat,
  BookImportIssue.unsupportedScan => s.appHomeScanUnsupported,
  BookImportIssue.protectedPdf => s.appHomePdfProtected,
  BookImportIssue.pdfLimit => s.appHomePdfLimit,
  BookImportIssue.fileLimit => s.appHomeBookLimit,
  BookImportIssue.countLimit => s.appHomeImportCountLimit,
};

/// Shows a structured summary for a newly imported local book (EPUB, CBZ, TXT,
/// Markdown, or supported PDF).
Future<void> showImportSummaryDialog(
  BuildContext context, {
  required Book book,
  VoidCallback? onOpen,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final chapterLabel = context.l10n.bookCount(book.count);
    final downloaded = book.downloaded;
    final availability = book.count == 0
        ? context.l10n.noChaptersAvailable
        : downloaded == null
        ? null
        : downloaded == book.count
        ? context.l10n.bookReady
        : context.l10n.bookOfflineStatus(downloaded, book.count);
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.library_add_check_rounded),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(context.l10n.bookSummary)),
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
                title: Text(context.l10n.bookImported),
                subtitle: Text(chapterLabel, style: theme.textTheme.labelLarge),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.image_outlined),
                title: Text(context.l10n.bookImage),
                subtitle: Text(
                  book.hasCover
                      ? context.l10n.bookIncluded
                      : context.l10n.bookNoCover,
                  style: theme.textTheme.labelLarge,
                ),
              ),
              if (availability != null)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.offline_pin_outlined),
                  title: Text(context.l10n.bookAvailability),
                  subtitle: Text(
                    availability,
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
          child: Text(context.l10n.close),
        ),
        if (onOpen != null)
          FilledButton.icon(
            onPressed: () {
              if (ModalRoute.of(context)?.isCurrent != true) return;
              Navigator.pop(context);
              onOpen();
            },
            icon: const Icon(Icons.auto_stories_rounded, size: 18),
            label: Text(context.l10n.bookOpen),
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
    final ready = widget.availableChapters == widget.book.count &&
        widget.book.count > 0;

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
                  context.l10n.exportEpub,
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
            context.l10n.bookOfflineStatus(
              widget.availableChapters,
              widget.book.count,
            ),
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
                        widget.book.count == 0
                            ? context.l10n.noChaptersAvailable
                            : missing > 0
                            ? context.l10n.bookNeedsDownload(missing)
                            : context.l10n.bookUnavailable,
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
                title: Text(context.l10n.bookUseCover),
                subtitle: Text(
                  widget.book.hasCover
                      ? context.l10n.bookEmbed
                      : context.l10n.bookNoCover,
                ),
                value: _options.includeCover && widget.book.hasCover,
                onChanged: widget.book.hasCover
                    ? (v) => setState(
                        () => _options = _options.copyWith(includeCover: v),
                      )
                    : null,
              ),
              SwitchListTile.adaptive(
                title: Text(context.l10n.bookToc),
                subtitle: Text(context.l10n.bookTocHelp),
                value: _options.includeToc,
                onChanged: (v) =>
                    setState(() => _options = _options.copyWith(includeToc: v)),
              ),
              SwitchListTile.adaptive(
                title: Text(context.l10n.bookPrefix),
                subtitle: Text(
                  _options.numberedChapters
                      ? context.l10n.bookNumbered
                      : context.l10n.bookOriginal,
                ),
                value: _options.numberedChapters,
                onChanged: (v) => setState(
                  () => _options = _options.copyWith(numberedChapters: v),
                ),
              ),
              SwitchListTile.adaptive(
                title: Text(context.l10n.bookSpacing),
                subtitle: Text(
                  _options.relaxedSpacing
                      ? context.l10n.bookSpacingExtra
                      : context.l10n.bookSpacingNormal,
                ),
                value: _options.relaxedSpacing,
                onChanged: (v) => setState(
                  () => _options = _options.copyWith(relaxedSpacing: v),
                ),
              ),
            ],
          ),
          if (ready) ...[
            const SizedBox(height: Space.md),
            Text(
              context.l10n.bookFlowSaveNewFile,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: Space.lg),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.l10n.cancel),
              ),
              FilledButton.icon(
                onPressed: ready
                    ? () {
                        if (ModalRoute.isCurrentOf(context) == true) {
                          Navigator.pop(context, _options);
                        }
                      }
                    : null,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(context.l10n.exportEpub),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
