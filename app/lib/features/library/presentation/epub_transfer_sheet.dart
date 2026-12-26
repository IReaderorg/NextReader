import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../preferences/presentation/reader_controls.dart'
    show ReaderOptionSlider, sansReaderFamily, serifReaderFamily;
import '../../security/security_controller.dart';
import '../domain/library.dart';

part 'epub_appearance.dart';

String importFailureMessage(AppStrings s, Object error, {bool online = false}) {
  if (error is BookImportFailure) return importIssueMessage(s, error.issue);
  return online ? s.opdsImportFailed : s.appHomeImportFailed;
}

String importIssueMessage(AppStrings s, BookImportIssue issue) =>
    switch (issue) {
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

String epubExportMessage(AppStrings s, Object issue) => switch (issue) {
  EpubExportIssue.selection => s.bookFlowEpubSelection,
  EpubExportIssue.missing => s.bookFlowEpubMissing,
  EpubExportIssue.imagesRequired => s.bookFlowEpubImagesRequired,
  EpubExportIssue.translation => s.bookFlowEpubTranslation,
  EpubExportIssue.stale => s.bookFlowEpubStale,
  EpubExportIssue.limit => s.bookFlowEpubLimit,
  EpubExportIssue.unsupported => s.bookFlowEpubUnsupported,
  _ => s.bookFlowEpubFailed,
};

typedef SelectedEpubApproval = ({
  EpubSelection selection,
  EpubExportReview review,
  EpubExportOptions options,
});

typedef _SelectedSource = ({
  SelectedEpubExporter exporter,
  List<int> indices,
  String readRevision,
  bool Function() current,
});

Future<SelectedEpubApproval?> showSelectedEpubExportSheet(
  BuildContext context, {
  required Book book,
  required SelectedEpubExporter exporter,
  required List<int> indices,
  required String readRevision,
  required bool Function() current,
}) => sheet<SelectedEpubApproval>(
  context,
  _EpubExportSheet(
    book: book,
    availableChapters: indices.length,
    selected: (
      exporter: exporter,
      indices: indices,
      readRevision: readRevision,
      current: current,
    ),
  ),
);

class _EpubExportSheet extends StatefulWidget {
  const _EpubExportSheet({
    required this.book,
    required this.availableChapters,
    this.selected,
  });

  final Book book;
  final int availableChapters;
  final _SelectedSource? selected;

  @override
  State<_EpubExportSheet> createState() => _EpubExportSheetState();
}

class _EpubExportSheetState extends State<_EpubExportSheet> {
  late EpubExportOptions _options = EpubExportOptions(
    includeCover: widget.book.hasCover,
  );
  bool _customType = false;
  EpubTypography _style = const EpubTypography();
  bool _translated = false;
  bool _images = true;
  bool _pending = false;
  bool _interrupted = false;
  EpubExportIssue? _issue;
  ({EpubSelection selection, EpubExportReview review})? _approvedContent;

  @override
  void initState() {
    super.initState();
    if (widget.selected != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _preview();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.selected != null && ModalRoute.isCurrentOf(context) == false) {
      _interrupted = true;
    }
  }

  Future<void> _preview({bool? translated, bool? images}) async {
    final source = widget.selected!;
    if (_pending || _interrupted || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (!source.current()) {
      setState(() {
        _approvedContent = null;
        _issue = EpubExportIssue.stale;
      });
      return;
    }
    setState(() {
      _translated = translated ?? _translated;
      _images = images ?? _images;
      _pending = true;
      _approvedContent = null;
      _issue = null;
    });
    final selection = (
      indices: source.indices,
      translated: _translated,
      includeImages: !_translated && _images,
    );
    try {
      final review = await source.exporter.previewSelectedEpub(
        widget.book.id,
        selection,
      );
      if (!mounted) return;
      if (_interrupted ||
          !source.current() ||
          ModalRoute.isCurrentOf(context) != true ||
          review.readRevision != source.readRevision ||
          review.chapters != selection.indices.length ||
          (!selection.includeImages && review.images != 0)) {
        throw EpubExportIssue.stale;
      }
      _approvedContent = (selection: selection, review: review);
    } catch (issue) {
      _issue = issue is EpubExportIssue ? issue : EpubExportIssue.failed;
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  void _confirm() {
    if (ModalRoute.isCurrentOf(context) != true) return;
    // Keep the preset and custom draft independent while editing. Only the
    // chosen spacing mode is sent to the writer.
    final options = _customType
        ? _options.copyWith(typography: _style, relaxedSpacing: false)
        : _options;
    final source = widget.selected;
    if (source == null) {
      Navigator.pop(context, options);
      return;
    }
    final content = _approvedContent;
    if (_pending || _interrupted || content == null) return;
    if (!source.current()) {
      setState(() {
        _approvedContent = null;
        _issue = EpubExportIssue.stale;
      });
      return;
    }
    Navigator.pop(context, (
      selection: content.selection,
      review: content.review,
      options: options,
    ));
  }

  Widget _typography(BuildContext context) {
    final s = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.font, style: Theme.of(context).textTheme.titleSmall),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final (family, label) in [
                ('serif', s.fontSerif),
                ('sans-serif', s.fontSans),
                ('monospace', s.fontMono),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _style.family == family,
                  onSelected: (selected) {
                    if (selected) {
                      setState(() => _style = _style.copyWith(family: family));
                    }
                  },
                ),
            ],
          ),
          const SizedBox(height: Space.sm),
          ReaderOptionSlider(
            label: s.fontSize,
            min: 10,
            max: 32,
            value: _style.fontSize.toDouble(),
            format: (size) => s.readerSpacingPixels(s.formatNumber(size)),
            onCommit: (n) =>
                setState(() => _style = _style.copyWith(fontSize: n.round())),
          ),
          ReaderOptionSlider(
            label: s.bookFlowEpubHeadingSize,
            min: 100,
            max: 250,
            value: _style.headingPercent.toDouble(),
            format: s.readerProgressPercent,
            onCommit: (n) => setState(
              () => _style = _style.copyWith(headingPercent: n.round()),
            ),
          ),
          ReaderOptionSlider(
            label: s.paragraphSpacing,
            max: 250,
            value: _style.paragraphSpacing.toDouble(),
            format: s.bookFlowEpubEm,
            onCommit: (n) => setState(
              () => _style = _style.copyWith(paragraphSpacing: n.round()),
            ),
          ),
          _EpubSample(_style),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final missing = (widget.book.count - widget.availableChapters).clamp(
      0,
      widget.book.count,
    );
    final s = context.l10n;
    final selected = widget.selected;
    if (selected != null &&
        (_interrupted ||
            SecurityScope.maybeOf(context)?.sealed == true ||
            !selected.current())) {
      return Padding(
        padding: Space.sheet,
        child: ListTile(
          title: Text(s.bookFlowEpubStale),
          trailing: const CloseButton(),
        ),
      );
    }
    final review = _approvedContent?.review;
    final ready = selected != null
        ? review != null
        : widget.availableChapters == widget.book.count &&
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
                  selected == null ? s.exportEpub : s.bookFlowEpubSelected,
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
          if (selected != null) ...[
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(s.bookFlowEpubSavedTranslation),
              subtitle: Text(s.bookFlowEpubTextOnly),
              value: _translated,
              onChanged: _pending ? null : (v) => _preview(translated: v),
            ),
            if (!_translated)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.bookFlowEpubImages),
                value: _images,
                onChanged: _pending ? null : (v) => _preview(images: v),
              ),
            if (_pending) const LoadingBar(),
            if (review != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  s.bookFlowEpubCounts(review.chapters, review.images),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ),
            if (review?.language case final language? when language.isNotEmpty)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(s.language),
                subtitle: Text(language),
              ),
            if (_issue case final issue?) ...[
              Semantics(
                liveRegion: true,
                child: Text(
                  epubExportMessage(s, issue),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.error,
                  ),
                ),
              ),
              if (issue == EpubExportIssue.failed)
                TextButton(onPressed: _preview, child: Text(s.retry)),
            ],
          ] else
            Text(
              s.bookOfflineStatus(widget.availableChapters, widget.book.count),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: ready ? colors.primary : colors.error,
                fontWeight: FontWeight.w500,
              ),
            ),
          if (selected == null && !ready) ...[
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
                title: Text(s.bookFlowEpubCustomType),
                subtitle: _customType ? Text(s.bookFlowEpubFontHint) : null,
                value: _customType,
                onChanged: (v) => setState(() => _customType = v),
              ),
              if (_customType)
                _typography(context)
              else
                SwitchListTile.adaptive(
                  title: Text(s.bookSpacing),
                  subtitle: Text(
                    _options.relaxedSpacing
                        ? s.bookSpacingExtra
                        : s.bookSpacingNormal,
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
                onPressed: ready ? _confirm : null,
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
