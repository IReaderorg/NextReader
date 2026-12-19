import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/community_services.dart';
import '../reviews_service.dart';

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
  late final ReviewStore _store = widget.store ?? reviewStore;
  BookReview? _review;
  int _chapterCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant BookReviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != widget.bookId) _load();
  }

  Future<void> _load() async {
    final review = await _store.getBookReview(widget.bookId);
    final chapters = await _store.chapterReviews(widget.bookId);
    if (!mounted) return;
    setState(() {
      _review = review;
      _chapterCount = chapters.length;
    });
  }

  Future<void> _open() async {
    await sheet<void>(
      context,
      BookReviewsSheet(
        bookId: widget.bookId,
        bookTitle: widget.bookTitle,
        store: _store,
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final review = _review;
    final label = review == null
        ? (_chapterCount == 0
              ? 'No reviews yet'
              : '$_chapterCount chapter ${_chapterCount == 1 ? 'review' : 'reviews'}')
        : '${review.rating}/5 · ${review.headline.trim().isNotEmpty ? review.headline.trim() : 'Your review'}${_chapterCount > 0 ? ' · $_chapterCount ch.' : ''}';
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
                tooltip: review == null ? 'Write a review' : 'Edit review',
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

class BookReviewsSheet extends StatefulWidget {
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
  State<BookReviewsSheet> createState() => _BookReviewsSheetState();
}

class _BookReviewsSheetState extends State<BookReviewsSheet> {
  late final ReviewStore _store = widget.store ?? reviewStore;
  final _headline = TextEditingController();
  final _body = TextEditingController();
  int _rating = 5;
  bool _spoiler = false;
  bool _loading = true;
  bool _hasSaved = false;
  List<ChapterReview> _chapterReviews = const [];
  List<RemoteBookReviewItem> _remoteReviews = const [];
  bool _publishingRemote = false;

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
    final existing = await _store.getBookReview(widget.bookId);
    final chapters = await _store.chapterReviews(widget.bookId);
    List<RemoteBookReviewItem> remote = const [];
    try {
      remote = await communityRepository.fetchBookReviews(widget.bookTitle);
    } catch (_) {}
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
      _remoteReviews = remote;
      _loading = false;
    });
  }

  Future<void> _publishToSupabase() async {
    if (_publishingRemote) return;
    final text = [
      if (_headline.text.trim().isNotEmpty) _headline.text.trim(),
      if (_body.text.trim().isNotEmpty) _body.text.trim(),
    ].join('\n\n');
    if (text.isEmpty) {
      notify(context, 'Write review notes before publishing to Supabase.');
      return;
    }
    setState(() => _publishingRemote = true);
    try {
      await communityRepository.submitBookReview(
        bookTitle: widget.bookTitle,
        rating: _rating,
        reviewText: text,
      );
      if (!mounted) return;
      notify(context, 'Published review to Supabase book_reviews.');
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _publishingRemote = false);
    }
  }

  Future<void> _save() async {
    final review = BookReview(
      bookId: widget.bookId,
      rating: _rating,
      headline: _headline.text.trim(),
      body: _body.text.trim(),
      spoiler: _spoiler,
      updatedAt: DateTime.now().toUtc(),
    );
    await _store.saveBookReview(review);
    if (!mounted) return;
    notify(context, 'Review saved.');
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    await _store.deleteBookReview(widget.bookId);
    if (!mounted) return;
    notify(context, 'Review removed.');
    Navigator.of(context).pop();
  }

  Future<void> _copy() async {
    final review = BookReview(
      bookId: widget.bookId,
      rating: _rating,
      headline: _headline.text.trim(),
      body: _body.text.trim(),
      spoiler: _spoiler,
      updatedAt: DateTime.now().toUtc(),
    );
    await Clipboard.setData(
      ClipboardData(text: review.formatForShare(widget.bookTitle)),
    );
    if (mounted) notify(context, 'Review copied to clipboard.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Book review',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy review',
                icon: const Icon(Icons.copy_rounded),
                onPressed: _copy,
              ),
              if (_hasSaved)
                IconButton(
                  tooltip: 'Delete review',
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: _delete,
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
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var star = 1; star <= 5; star++)
                IconButton(
                  tooltip: '$star ${star == 1 ? 'star' : 'stars'}',
                  icon: Icon(
                    star <= _rating
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 32,
                    color: star <= _rating
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                  onPressed: () => setState(() => _rating = star),
                ),
            ],
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _headline,
            decoration: const InputDecoration(
              labelText: 'Headline (optional)',
              hintText: 'Short summary of your thoughts',
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _body,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'Review notes',
              hintText: 'Write your personal review for this book…',
            ),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Contains spoilers'),
            value: _spoiler,
            onChanged: (v) => setState(() => _spoiler = v),
          ),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _save,
                  child: const Text('Save review'),
                ),
              ),
              const SizedBox(width: Space.sm),
              OutlinedButton.icon(
                onPressed: _publishingRemote ? null : _publishToSupabase,
                icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                label: const Text('Publish'),
              ),
            ],
          ),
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
                leading: CircleAvatar(
                  backgroundColor: colors.secondaryContainer,
                  foregroundColor: colors.onSecondaryContainer,
                  child: Text('${item.rating}★'),
                ),
                title: Text(item.username.isEmpty ? 'Reader' : item.username),
                subtitle: Text(item.reviewText),
              ),
          ],
          if (_chapterReviews.isNotEmpty) ...[
            const SizedBox(height: Space.lg),
            const SectionHeader('Chapter impressions'),
            for (final item in _chapterReviews)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: colors.primaryContainer,
                  foregroundColor: colors.onPrimaryContainer,
                  child: Text('${item.rating}★'),
                ),
                title: Text(item.chapterTitle),
                subtitle: item.note.isEmpty ? null : Text(item.note),
                trailing: IconButton(
                  tooltip: 'Delete chapter review',
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () async {
                    await _store.deleteChapterReview(
                      widget.bookId,
                      item.chapterIndex,
                    );
                    if (mounted) await _load();
                  },
                ),
              ),
          ],
        ],
      ),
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
  final activeStore = store ?? reviewStore;
  final existing = await activeStore.getChapterReview(bookId, chapterIndex);
  if (!context.mounted) return;
  final note = TextEditingController(text: existing?.note ?? '');
  var rating = existing?.rating ?? 5;
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Chapter review'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                chapterTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: Space.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var star = 1; star <= 5; star++)
                    IconButton(
                      tooltip: '$star ${star == 1 ? 'star' : 'stars'}',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        star <= rating
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color: star <= rating
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () => setDialogState(() => rating = star),
                    ),
                ],
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: note,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Impression',
                  hintText: 'Jot down a thought about this chapter…',
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (existing != null)
            TextButton(
              onPressed: () async {
                await activeStore.deleteChapterReview(bookId, chapterIndex);
                if (dialog.mounted) Navigator.pop(dialog, false);
              },
              child: const Text('Delete'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (saved == true) {
    await activeStore.saveChapterReview(
      ChapterReview(
        bookId: bookId,
        chapterIndex: chapterIndex,
        chapterTitle: chapterTitle,
        rating: rating,
        note: note.text.trim(),
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    if (context.mounted) notify(context, 'Chapter review saved.');
  }
  note.dispose();
}
