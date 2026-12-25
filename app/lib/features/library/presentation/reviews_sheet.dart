import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart' show LoadingBar, LoadingSpinner;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/community_services.dart';
import '../../community/presentation/discord_share.dart'
    show shareDiscordActivity;
import '../../community/presentation/community_controls.dart'
    show CommunityFeedback;
import '../reviews_service.dart';

ReviewStore _reviews(BuildContext context, ReviewStore? store) =>
    store ?? AppServicesScope.maybeOf(context)?.reviews ?? reviewStore;

class _ReviewLoadError extends StatelessWidget {
  const _ReviewLoadError(this.retry);
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.spaceBetween,
    overflowAlignment: OverflowBarAlignment.start,
    spacing: Space.sm,
    children: [
      Semantics(liveRegion: true, child: Text(context.l10n.reviewLoadFailed)),
      TextButton(onPressed: retry, child: Text(context.l10n.retry)),
    ],
  );
}

enum _WriteFailure { save, remove }

class _ReviewWriteError extends StatelessWidget {
  const _ReviewWriteError(this.failure);
  final _WriteFailure failure;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      failure == _WriteFailure.remove
          ? context.l10n.reviewRemoveFailed
          : context.l10n.reviewSaveFailed,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}

class _ReviewBadge extends StatelessWidget {
  const _ReviewBadge(this.rating, {this.community = false});
  final int rating;
  final bool community;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CircleAvatar(
      backgroundColor: community
          ? colors.secondaryContainer
          : colors.primaryContainer,
      foregroundColor: community
          ? colors.onSecondaryContainer
          : colors.onPrimaryContainer,
      child: Text(
        context.l10n.reviewBadge(rating),
        semanticsLabel: context.l10n.reviewStars(rating),
      ),
    );
  }
}

class _ReviewStars extends StatelessWidget {
  const _ReviewStars(this.rating, this.onChanged, {this.compact = false});
  final int rating;
  final ValueChanged<int> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        for (var star = 1; star <= 5; star++)
          Semantics(
            selected: star == rating,
            child: IconButton(
              tooltip: context.l10n.reviewStars(star),
              visualDensity: compact ? VisualDensity.compact : null,
              icon: Icon(
                star <= rating ? Icons.star_rounded : Icons.star_border_rounded,
                size: compact ? null : 32,
                color: star <= rating
                    ? colors.primary
                    : colors.onSurfaceVariant,
              ),
              onPressed: () => onChanged(star),
            ),
          ),
      ],
    );
  }
}

/// Compact IReader-style review strip placed on Book Detail above Chapters.
class BookReviewStrip extends StatefulWidget {
  const BookReviewStrip({
    super.key,
    required this.bookId,
    required this.bookTitle,
    this.store,
  });

  final int bookId;
  final String bookTitle;
  final ReviewStore? store;

  @override
  State<BookReviewStrip> createState() => _BookReviewStripState();
}

class _BookReviewStripState extends State<BookReviewStrip> {
  ReviewStore? _store;
  late Future<(BookReview?, int)> _summary;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(BookReviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind(force: oldWidget.bookId != widget.bookId);
  }

  void _bind({bool force = false}) {
    final store = _reviews(context, widget.store);
    if (!force && store == _store) return;
    _store = store;
    _summary = (
      store.getBookReview(widget.bookId),
      store.chapterReviewCount(widget.bookId),
    ).wait;
  }

  void _refresh() => setState(() => _bind(force: true));

  Future<void> _open() async {
    await sheet<void>(
      context,
      BookReviewsSheet(
        bookId: widget.bookId,
        bookTitle: widget.bookTitle,
        store: _store,
      ),
    );
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<(BookReview?, int)>(
    key: ValueKey((widget.bookId, _store)),
    future: _summary,
    builder: (context, snapshot) {
      if (snapshot.hasError) return _ReviewLoadError(_refresh);
      final summary = snapshot.data;
      if (summary == null) {
        return const SizedBox(
          height: Space.target,
          child: Center(child: LoadingBar()),
        );
      }
      return _strip(context, summary.$1, summary.$2);
    },
  );

  Widget _strip(BuildContext context, BookReview? review, int chapterCount) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    final label = review == null
        ? (chapterCount == 0
              ? strings.reviewEmpty
              : strings.reviewChapterCount(chapterCount))
        : strings.reviewSummary(
            review.rating,
            review.headline.trim(),
            chapterCount,
          );
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: _open,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(
              review == null ? Icons.star_border_rounded : Icons.star_rounded,
              color: review == null ? colors.onSurfaceVariant : colors.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: review == null
                      ? colors.onSurfaceVariant
                      : colors.onSurface,
                  fontWeight: review == null
                      ? FontWeight.w400
                      : FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Material(
              color: colors.primary,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: review == null
                    ? context.l10n.reviewWrite
                    : context.l10n.reviewEdit,
                icon: Icon(
                  Icons.rate_review_outlined,
                  size: 18,
                  color: colors.onPrimary,
                ),
                onPressed: _open,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class BookReviewsSheet extends StatelessWidget {
  const BookReviewsSheet({
    super.key,
    required this.bookId,
    required this.bookTitle,
    this.store,
  });

  final int bookId;
  final String bookTitle;
  final ReviewStore? store;

  @override
  Widget build(BuildContext context) {
    final source = _reviews(context, store);
    return _BookReviewEditor(
      key: ValueKey((bookId, source)),
      bookId: bookId,
      bookTitle: bookTitle,
      store: source,
      community:
          AppServicesScope.maybeOf(context)?.community ?? communityRepository,
    );
  }
}

class _BookReviewEditor extends StatefulWidget {
  const _BookReviewEditor({
    super.key,
    required this.bookId,
    required this.bookTitle,
    required this.store,
    required this.community,
  });

  final int bookId;
  final String bookTitle;
  final ReviewStore store;
  final CommunityRepository community;

  @override
  State<_BookReviewEditor> createState() => _BookReviewsSheetState();
}

class _BookReviewsSheetState extends State<_BookReviewEditor> {
  bool _loadFailed = false;
  bool _writing = false;
  _WriteFailure? _writeError;
  final _headline = TextEditingController();
  final _body = TextEditingController();
  int _rating = 5;
  bool _spoiler = false;
  bool _loading = true;
  bool _hasSaved = false;
  List<ChapterReview> _chapterReviews = const [];
  List<RemoteBookReviewItem> _remoteReviews = const [];
  bool _publishingRemote = false;
  bool _findingReviews = false;
  bool _noReviews = false;
  int _remoteRequest = 0;

  @override
  void didUpdateWidget(_BookReviewEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.community != widget.community ||
        oldWidget.bookTitle != widget.bookTitle) {
      _remoteRequest++;
      _remoteReviews = const [];
      _findingReviews = false;
      _noReviews = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _headline.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loadFailed) {
      setState(() {
        _loadFailed = false;
        _loading = true;
      });
    }
    try {
      final (existing, chapters) = await (
        widget.store.getBookReview(widget.bookId),
        widget.store.chapterReviews(widget.bookId),
      ).wait;
      if (!mounted) return;
      setState(() {
        _hasSaved = existing != null;
        if (existing != null) {
          _rating = existing.rating;
          _headline.text = existing.headline;
          _body.text = existing.body;
          _spoiler = existing.spoiler;
        }
        _chapterReviews = chapters;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadFailed = true;
          _loading = false;
        });
      }
      return;
    }
  }

  // Looking up public reviews discloses a private library title. Wait for
  // an explicit lookup or an approved publication before contacting a server.
  Future<void> _loadRemote() async {
    final request = ++_remoteRequest;
    setState(() {
      _findingReviews = true;
      _noReviews = false;
    });
    try {
      final remote = await widget.community.fetchBookReviews(widget.bookTitle);
      if (mounted && request == _remoteRequest) {
        setState(() {
          _remoteReviews = remote;
          _noReviews = remote.isEmpty;
        });
      }
    } catch (error) {
      if (mounted && request == _remoteRequest) {
        final s = context.l10n;
        notify(
          context,
          error is CommunityBackendException
              ? s.communityFailure(error.issue)
              : s.reviewLoadFailed,
        );
      }
    } finally {
      if (mounted && request == _remoteRequest) {
        setState(() => _findingReviews = false);
      }
    }
  }

  Future<void> _shareSavedReview(DiscordSharing sharing) async {
    if (_publishingRemote || _writing || !_hasSaved) return;
    final id = widget.bookId;
    final title = widget.bookTitle;
    final store = widget.store;
    setState(() => _publishingRemote = true);
    try {
      final saved = await store.getBookReview(id);
      if (!mounted ||
          widget.bookId != id ||
          widget.bookTitle != title ||
          widget.store != store ||
          !identical(widget.community, sharing)) {
        return;
      }
      if (saved == null || saved.spoiler || _spoiler) {
        notify(context, context.l10n.discordActivitySavedOnly);
        return;
      }
      if (saved.body.trim().isEmpty && saved.headline.trim().isEmpty) {
        notify(context, context.l10n.reviewPublishEmpty);
        return;
      }
      await shareDiscordActivity(
        context,
        sharing: sharing,
        kind: 'review',
        title: title,
        number: saved.rating,
        detail: saved.body.trim().isEmpty ? saved.headline : saved.body,
      );
    } catch (_) {
      if (mounted) notify(context, context.l10n.reviewLoadFailed);
    } finally {
      if (mounted) setState(() => _publishingRemote = false);
    }
  }

  Future<void> _publishReview() async {
    if (_publishingRemote) return;
    final review = _currentReview();
    final text = [
      if (review.headline.isNotEmpty) review.headline,
      if (review.body.isNotEmpty) review.body,
    ].join('\n\n');
    if (text.isEmpty) {
      notify(context, context.l10n.reviewPublishEmpty);
      return;
    }
    setState(() => _publishingRemote = true);
    final community = widget.community;
    final bookTitle = widget.bookTitle;
    try {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.reviewPublishConfirm,
        review.spoiler ? s.reviewPublishSpoilers : s.reviewPublishAudience,
        action: s.reviewPublish,
      );
      if (!mounted ||
          !approved ||
          community != widget.community ||
          bookTitle != widget.bookTitle) {
        return;
      }
      await community.submitBookReview(
        bookTitle: bookTitle,
        rating: review.rating,
        reviewText: text,
      );
      if (!mounted ||
          community != widget.community ||
          bookTitle != widget.bookTitle) {
        return;
      }
      notify(context, context.l10n.reviewPublished);
      await _loadRemote();
    } catch (error) {
      if (mounted &&
          community == widget.community &&
          bookTitle == widget.bookTitle) {
        final s = context.l10n;
        notify(
          context,
          error is CommunityBackendException
              ? s.communityFailure(error.issue)
              : s.reviewPublishFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _publishingRemote = false);
    }
  }

  Future<void> _write({bool delete = false, int? removeChapter}) async {
    if (_writing) return;
    setState(() {
      _writing = true;
      _writeError = null;
    });
    try {
      if (removeChapter != null) {
        await widget.store.deleteChapterReview(widget.bookId, removeChapter);
        if (!mounted) return;
        // Refresh only the deleted row. Preserve any unsaved draft.
        setState(() {
          _chapterReviews = [
            for (final item in _chapterReviews)
              if (item.chapterIndex != removeChapter) item,
          ];
        });
        return;
      }
      if (delete) {
        await widget.store.deleteBookReview(widget.bookId);
      } else {
        await widget.store.saveBookReview(_currentReview());
      }
      if (!mounted) return;
      notify(
        context,
        delete ? context.l10n.reviewRemoved : context.l10n.reviewSaved,
      );
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _writeError = delete || removeChapter != null
              ? _WriteFailure.remove
              : _WriteFailure.save;
        });
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  BookReview _currentReview() => BookReview(
    bookId: widget.bookId,
    rating: _rating,
    headline: _headline.text.trim(),
    body: _body.text.trim(),
    spoiler: _spoiler,
    updatedAt: DateTime.now().toUtc(),
  );

  Future<void> _copy() {
    final review = _currentReview();
    final strings = context.l10n;
    return copyText(
      context,
      [
        strings.reviewShareTitle(widget.bookTitle, review.rating),
        if (review.headline.isNotEmpty) review.headline,
        if (review.body.isNotEmpty) review.body,
      ].join('\n'),
      success: strings.reviewCopied,
      onFailure: () => notify(context, strings.reviewCopyFailed),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loadFailed) {
      return Padding(padding: Space.sheet, child: _ReviewLoadError(_load));
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: LoadingSpinner()),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: Space.sheet,
      itemCount: _chapterReviews.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return _editor(context);
        final item = _chapterReviews[index - 1];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: _ReviewBadge(item.rating),
          title: Text(item.chapterTitle),
          subtitle: item.note.isEmpty ? null : Text(item.note),
          trailing: IconButton(
            tooltip: context.l10n.reviewDeleteChapter,
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: _writing
                ? null
                : () => _write(removeChapter: item.chapterIndex),
          ),
        );
      },
    );
  }

  Widget _editor(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                context.l10n.reviewBook,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: context.l10n.reviewCopy,
              icon: const Icon(Icons.copy_rounded),
              onPressed: _copy,
            ),
            if (_hasSaved)
              IconButton(
                tooltip: context.l10n.reviewDelete,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: _writing ? null : () => _write(delete: true),
              ),
          ],
        ),
        Text(
          widget.bookTitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: Space.md),
        _ReviewStars(_rating, (rating) => setState(() => _rating = rating)),
        const SizedBox(height: Space.sm),
        TextField(
          controller: _headline,
          decoration: InputDecoration(
            labelText: context.l10n.reviewHeadline,
            hintText: context.l10n.reviewHeadlineHint,
          ),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: Space.sm),
        TextField(
          controller: _body,
          minLines: 3,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: context.l10n.reviewNotes,
            hintText: context.l10n.reviewNotesHint,
          ),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(context.l10n.reviewSpoilers),
          value: _spoiler,
          onChanged: (v) => setState(() => _spoiler = v),
        ),
        const SizedBox(height: Space.sm),
        if (_writeError case final failure?) _ReviewWriteError(failure),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: _writing ? null : () => _write(),
                child: Text(context.l10n.reviewSave),
              ),
            ),
            const SizedBox(width: Space.sm),
            OutlinedButton.icon(
              onPressed: _publishingRemote ? null : _publishReview,
              icon: const Icon(Icons.cloud_upload_outlined, size: 18),
              label: Text(context.l10n.reviewPublish),
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        if (widget.community case final DiscordSharing sharing
            when _hasSaved && !_spoiler)
          ActionTile(
            icon: Icons.share_outlined,
            title: context.l10n.discordActivityReview,
            subtitle: context.l10n.discordActivitySavedOnly,
            onTap: _publishingRemote || _writing
                ? null
                : () => _shareSavedReview(sharing),
          ),
        ActionTile(
          icon: Icons.public_rounded,
          title: _findingReviews
              ? context.l10n.reviewLookupLoading
              : context.l10n.reviewLookup,
          subtitle: context.l10n.reviewLookupHint,
          onTap: _findingReviews || _publishingRemote ? null : _loadRemote,
        ),
        if (_noReviews) Text(context.l10n.reviewLookupEmpty),
        if (_remoteReviews.isNotEmpty) ...[
          const SizedBox(height: Space.lg),
          SectionHeader(
            context.l10n.communityReviews,
            icon: Icons.public_rounded,
            count: _remoteReviews.length,
          ),
          for (final item in _remoteReviews)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ReviewBadge(item.rating, community: true),
              title: Text(
                item.username.isEmpty ? context.l10n.reader : item.username,
              ),
              subtitle: Text(item.reviewText),
            ),
        ],
        if (_chapterReviews.isNotEmpty) ...[
          const SizedBox(height: Space.lg),
          SectionHeader(context.l10n.reviewImpressions),
        ],
      ],
    );
  }
}

/// Quick chapter impression dialog triggered from the Reader overflow menu.
Future<void> showChapterReviewDialog(
  BuildContext context, {
  required int bookId,
  required int chapterIndex,
  required String chapterTitle,
  ReviewStore? store,
}) async {
  final activeStore = _reviews(context, store);
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _ChapterReviewDialog(
      store: activeStore,
      bookId: bookId,
      chapterIndex: chapterIndex,
      chapterTitle: chapterTitle,
    ),
  );
  if (saved == true && context.mounted) {
    notify(context, context.l10n.reviewChapterSaved);
  }
}

class _ChapterReviewDialog extends StatefulWidget {
  const _ChapterReviewDialog({
    required this.store,
    required this.bookId,
    required this.chapterIndex,
    required this.chapterTitle,
  });

  final ReviewStore store;
  final int bookId;
  final int chapterIndex;
  final String chapterTitle;

  @override
  State<_ChapterReviewDialog> createState() => _ChapterReviewDialogState();
}

class _ChapterReviewDialogState extends State<_ChapterReviewDialog> {
  final _note = TextEditingController();
  bool _loading = true;
  bool _loadFailed = false;
  bool _hasSaved = false;
  bool _writing = false;
  _WriteFailure? _error;
  int _rating = 5;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loadFailed) {
      setState(() {
        _loadFailed = false;
        _loading = true;
      });
    }
    try {
      final review = await widget.store.getChapterReview(
        widget.bookId,
        widget.chapterIndex,
      );
      if (!mounted) return;
      setState(() {
        _hasSaved = review != null;
        _note.text = review?.note ?? '';
        _rating = review?.rating ?? 5;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadFailed = true;
          _loading = false;
        });
      }
    }
  }

  Future<void> _write({bool delete = false}) async {
    if (_writing) return;
    setState(() {
      _writing = true;
      _error = null;
    });
    try {
      if (delete) {
        await widget.store.deleteChapterReview(
          widget.bookId,
          widget.chapterIndex,
        );
      } else {
        await widget.store.saveChapterReview(
          ChapterReview(
            bookId: widget.bookId,
            chapterIndex: widget.chapterIndex,
            chapterTitle: widget.chapterTitle,
            rating: _rating,
            note: _note.text.trim(),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      }
      if (mounted) Navigator.pop(context, !delete);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = delete ? _WriteFailure.remove : _WriteFailure.save;
          _writing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.reviewChapter),
    content: SingleChildScrollView(
      child: _loading
          ? const LoadingBar()
          : _loadFailed
          ? _ReviewLoadError(_load)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.chapterTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: Space.sm),
                _ReviewStars(
                  _rating,
                  (rating) => setState(() => _rating = rating),
                  compact: true,
                ),
                const SizedBox(height: Space.sm),
                TextField(
                  controller: _note,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(
                    labelText: context.l10n.reviewImpression,
                    hintText: context.l10n.reviewImpressionHint,
                  ),
                ),
                if (_error case final failure?) _ReviewWriteError(failure),
              ],
            ),
    ),
    actions: [
      if (_hasSaved)
        TextButton(
          onPressed: _writing ? null : () => _write(delete: true),
          child: Text(context.l10n.delete),
        ),
      TextButton(
        onPressed: _writing ? null : () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel),
      ),
      if (!_loading && !_loadFailed)
        FilledButton(
          onPressed: _writing ? null : () => _write(),
          child: Text(context.l10n.save),
        ),
    ],
  );
}

Future<void> showChapterComments(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  required int chapterIndex,
  required String chapterTitle,
}) async {
  await sheet<void>(
    context,
    _ChapterComments(
      store: _reviews(context, null),
      community:
          AppServicesScope.maybeOf(context)?.community ?? communityRepository,
      bookId: bookId,
      bookTitle: bookTitle,
      chapterIndex: chapterIndex,
      chapterTitle: chapterTitle,
    ),
  );
}

class _ChapterComments extends StatefulWidget {
  const _ChapterComments({
    required this.store,
    required this.community,
    required this.bookId,
    required this.bookTitle,
    required this.chapterIndex,
    required this.chapterTitle,
  });

  final ReviewStore store;
  final CommunityRepository community;
  final int bookId, chapterIndex;
  final String bookTitle, chapterTitle;

  @override
  State<_ChapterComments> createState() => _ChapterCommentsState();
}

class _ChapterCommentsState extends State<_ChapterComments> {
  late Future<ChapterReview?> _local = _read();
  bool _busy = false;
  List<RemoteChapterReviewItem>? _remote;

  Future<ChapterReview?> _read() =>
      widget.store.getChapterReview(widget.bookId, widget.chapterIndex);

  void _reload() {
    final next = _read();
    setState(() {
      _local = next;
    });
  }

  Future<void> _write() async {
    await showChapterReviewDialog(
      context,
      bookId: widget.bookId,
      chapterIndex: widget.chapterIndex,
      chapterTitle: widget.chapterTitle,
      store: widget.store,
    );
    if (mounted) _reload();
  }

  Future<void> _community({ChapterReview? publish}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        publish == null ? s.readerLoadComments : s.reviewPublishConfirm,
        publish == null ? s.readerFetchConsent : s.readerPublishConsent,
        action: publish == null ? s.readerLoadComments : s.reviewPublish,
      );
      if (!mounted || !approved || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (publish != null) {
        final saved = await widget.community.submitChapterReview(
          bookTitle: widget.bookTitle,
          chapterName: widget.chapterTitle,
          rating: publish.rating,
          reviewText: publish.note,
        );
        if (!mounted) return;
        setState(
          () => _remote = [
            saved,
            for (final item in _remote ?? const <RemoteChapterReviewItem>[])
              if (item.id != saved.id) item,
          ],
        );
        notify(context, context.l10n.reviewPublished);
      } else {
        final items = await widget.community.fetchChapterReviews(
          widget.bookTitle,
        );
        if (!mounted) return;
        setState(
          () => _remote = [
            for (final item in items)
              if (item.chapterName.trim() == widget.chapterTitle.trim() &&
                  item.bookTitle.trim() == widget.bookTitle.trim())
                item,
          ],
        );
      }
    } catch (error) {
      if (!mounted) return;
      final s = context.l10n;
      notify(
        context,
        error is CommunityBackendException
            ? s.communityFailure(error.issue)
            : publish == null
            ? s.reviewLoadFailed
            : s.reviewPublishFailed,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final remote = _remote;
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          s.reviewImpressions,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(widget.chapterTitle, maxLines: 3, overflow: TextOverflow.ellipsis),
        FutureBuilder<ChapterReview?>(
          future: _local,
          builder: (context, snapshot) {
            if (snapshot.hasError) return _ReviewLoadError(_reload);
            if (snapshot.connectionState != ConnectionState.done) {
              return const LoadingBar();
            }
            final mine = snapshot.data;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (mine != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: _ReviewBadge(mine.rating),
                    title: Text(s.reviewYours),
                    subtitle: Text(mine.note),
                  ),
                Wrap(
                  spacing: Space.sm,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _write,
                      icon: Icon(
                        mine == null ? Icons.add : Icons.edit_outlined,
                      ),
                      label: Text(mine == null ? s.reviewWrite : s.reviewEdit),
                    ),
                    if (mine != null && mine.note.trim().isNotEmpty)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _community(publish: mine),
                        child: Text(s.reviewPublish),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
        const Divider(),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _community(),
          icon: const Icon(Icons.forum_outlined),
          label: Text(s.readerLoadComments),
        ),
        if (_busy) const LoadingBar(),
        if (remote != null && remote.isEmpty) Text(s.reviewEmpty),
        if (remote != null)
          for (final review in remote)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _ReviewBadge(review.rating, community: true),
              title: Text(
                review.username.isEmpty ? s.community : review.username,
              ),
              subtitle: Text(review.reviewText),
            ),
      ],
    );
  }
}
