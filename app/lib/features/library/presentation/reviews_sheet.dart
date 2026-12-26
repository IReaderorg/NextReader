import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart' show LoadingBar, LoadingSpinner;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../security/security_controller.dart';
import '../../community/community_services.dart';
import '../../community/presentation/discord_share.dart'
    show shareDiscordActivity;
import '../../community/presentation/community_controls.dart'
    show CommunityFeedback;
import '../reviews_service.dart';

ReviewStore _reviews(BuildContext context, ReviewStore? store) =>
    store ?? AppServicesScope.maybeOf(context)?.reviews ?? reviewStore;

// Keep local drafts usable when a public action loses permission. Even a
// brief private session invalidates confirmations that are still open.
mixin _ReviewPrivacy<T extends StatefulWidget> on State<T> {
  SecurityController? _security;
  ReadingPreferences? _reading;
  int _revision = 0;
  int? _cover;

  bool get _publicAllowed =>
      _security?.sealed != true && _reading?.incognito != true;

  Future<({ReviewedPublications publisher, String token})?> _confirmPublication(
    CommunityRepository owner,
    PublicReviewDraft draft, {
    required bool Function() current,
    bool spoiler = false,
    Future<bool> Function(String, String, String)? confirm,
  }) async {
    if (owner is! ReviewedPublications) {
      notify(context, context.l10n.bookFlowReviewUpgrade);
      return null;
    }
    final publisher = owner as ReviewedPublications;
    final preview = await publisher.reviewPublication(draft);
    if (!mounted || !current()) return null;
    final s = context.l10n;
    if (preview == null) {
      notify(context, s.bookFlowReviewUpgrade);
      return null;
    }
    if (preview.account.trim().isEmpty ||
        preview.destination.trim().isEmpty ||
        preview.approval.trim().isEmpty) {
      notify(context, s.reviewPublishFailed);
      return null;
    }
    final chapter = draft.chapterName;
    final detail = [
      s.bookFlowReviewDestination(preview.account, preview.destination),
      if (chapter != null) ...[
        s.readerPublishConsent,
        draft.bookTitle,
      ] else
        spoiler ? s.reviewPublishSpoilers : s.reviewPublishAudience,
      s.reviewShareTitle(chapter ?? draft.bookTitle, draft.rating),
      draft.reviewText,
    ].join('\n\n');
    final approved = confirm == null
        ? await confirmReaderAction(
            context,
            s.reviewPublishConfirm,
            detail,
            action: s.reviewPublish,
          )
        : await confirm(s.reviewPublishConfirm, detail, s.reviewPublish);
    if (!mounted || !approved || !current()) return null;
    return (publisher: publisher, token: preview.approval);
  }

  void _privacyChanged() {
    if (!_publicAllowed || _cover != _security?.coverSession) _revision++;
    _cover = _security?.coverSession;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (identical(_security, security) && identical(_reading, reading)) return;
    _revision++;
    _security?.removeListener(_privacyChanged);
    _reading?.removeListener(_privacyChanged);
    _security = security;
    _reading = reading;
    _cover = security?.coverSession;
    security?.addListener(_privacyChanged);
    reading?.addListener(_privacyChanged);
  }

  @override
  void dispose() {
    _security?.removeListener(_privacyChanged);
    _reading?.removeListener(_privacyChanged);
    super.dispose();
  }
}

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

enum _WriteFailure {
  save,
  remove,
  changed,
  upgrade;

  static _WriteFailure from(Object error, {required bool deleting}) =>
      switch (error) {
        ReviewEditIssue.changed => changed,
        ReviewEditIssue.upgrade => upgrade,
        _ => deleting ? remove : save,
      };

  String message(AppStrings s) => switch (this) {
    save => s.reviewSaveFailed,
    remove => s.reviewRemoveFailed,
    changed => s.reviewChanged,
    upgrade => s.reviewServerUpgrade,
  };
}

class _ReviewWriteError extends StatelessWidget {
  const _ReviewWriteError(this.failure);
  final _WriteFailure failure;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      failure.message(context.l10n),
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
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          context.l10n.reviewBadge(rating),
          semanticsLabel: context.l10n.reviewStars(rating),
        ),
      ),
    );
  }
}

class _ReviewStars extends StatelessWidget {
  const _ReviewStars(this.rating, this.onChanged, {this.compact = false});
  final int rating;
  final ValueChanged<int>? onChanged;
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
              visualDensity: VisualDensity.standard,
              icon: Icon(
                star <= rating ? Icons.star_rounded : Icons.star_border_rounded,
                size: compact ? null : 32,
                color: star <= rating
                    ? colors.primary
                    : colors.onSurfaceVariant,
              ),
              onPressed: onChanged == null ? null : () => onChanged!(star),
            ),
          ),
      ],
    );
  }
}

/// A saved rating is independent from a draft and from a public post.
/// Only an explicit local write or confirmed discard can replace the draft.
mixin _ReviewDraft<T extends StatefulWidget> on State<T> {
  bool _writing = false;
  bool _confirming = false;
  bool _closing = false;
  bool _textEdited = false;
  Object? _owner;
  ModalRoute<dynamic>? _prompt;
  bool get _dirty;
  bool get _textChanged;
  Object get _draft;
  String get _draftTitle;
  bool get _current =>
      mounted && !_closing && ModalRoute.isCurrentOf(context) == true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = AppServicesScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    final owner = (security, services?.reviews, services?.community);
    _owner ??= owner;
    // A temporary privacy cover only suspends public actions. An actual
    // lock or replacement of the owning services ends this editor session.
    if (_closing || (_owner == owner && security?.session.locked != true)) {
      return;
    }
    _closing = true;
    final route = ModalRoute.of(context);
    _dismissPrompt();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _dismissPrompt() {
    final prompt = _prompt;
    _prompt = null;
    if (prompt == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
    });
  }

  @override
  void dispose() {
    _dismissPrompt();
    super.dispose();
  }

  void _typing(String _) {
    final changed = _textChanged;
    if (changed != _textEdited) setState(() => _textEdited = changed);
  }

  Future<bool> _confirm(String title, String detail, String action) async {
    if (_writing || _confirming || !_current) return false;
    final draft = _draft;
    _confirming = true;
    try {
      final approved = await confirmReaderAction(
        context,
        title,
        detail,
        action: action,
        onRoute: (route) {
          _prompt = route;
          if (!mounted || _closing) _dismissPrompt();
        },
      );
      return approved && _current && draft == _draft;
    } finally {
      _prompt = null;
      _confirming = false;
    }
  }

  Future<bool> _discard() async {
    if (_writing || _confirming || !_current) return false;
    if (!_dirty) return true;
    final s = context.l10n;
    return _confirm(_draftTitle, s.providerDiscard, s.readerLeaveUnsaved);
  }

  Future<bool> _delete(String title) {
    final s = context.l10n;
    return _confirm(title, s.reviewDeleteLocalHint, s.delete);
  }

  Future<void> _leave() async {
    final draft = _draft;
    if (await _discard() && _current && draft == _draft) _finish();
  }

  void _finish([bool? result]) {
    if (!mounted || _closing) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    _closing = true;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      // Another screen may have appeared while the review was being saved.
      navigator.removeRoute(route, result);
    }
  }

  Widget _protected(Widget child) => PopScope<Object?>(
    canPop: !_writing && !_dirty,
    onPopInvokedWithResult: (popped, _) {
      if (popped) {
        _closing = true;
      } else if (_dirty && !_writing) {
        _leave();
      }
    },
    child: _closing ? const SizedBox.shrink() : child,
  );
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
  bool _opening = false;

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
    if (_opening || ModalRoute.isCurrentOf(context) == false) return;
    final id = widget.bookId;
    final store = _store;
    _opening = true;
    try {
      await sheet<void>(
        context,
        BookReviewsSheet(bookId: id, bookTitle: widget.bookTitle, store: store),
        enableDrag: false,
      );
    } finally {
      _opening = false;
    }
    if (mounted && widget.bookId == id && identical(store, _store)) _refresh();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<(BookReview?, int)>(
    key: ValueKey((widget.bookId, _store)),
    future: _summary,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done &&
          snapshot.hasError) {
        return _ReviewLoadError(_refresh);
      }
      final summary = snapshot.data;
      if (summary == null || snapshot.connectionState != ConnectionState.done) {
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
                maxLines: 2,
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

class _BookReviewsSheetState extends State<_BookReviewEditor>
    with _ReviewDraft<_BookReviewEditor>, _ReviewPrivacy<_BookReviewEditor> {
  bool _loadFailed = false;
  _WriteFailure? _writeError;
  final _headline = TextEditingController();
  final _body = TextEditingController();
  int _rating = 5;
  bool _spoiler = false;
  bool _loading = false;
  BookReview? _saved;
  List<ChapterReview> _chapterReviews = const [];
  List<RemoteBookReviewItem> _remoteReviews = const [];
  bool _publishingRemote = false;
  bool _findingReviews = false;
  bool _noReviews = false;
  int _remoteRequest = 0;
  int _publication = 0;
  bool _viewingChapter = false;

  @override
  String get _draftTitle => context.l10n.reviewBook;

  @override
  Object get _draft =>
      (widget.bookId, _saved, _headline.text, _body.text, _rating, _spoiler);

  @override
  bool get _textChanged =>
      _headline.text != (_saved?.headline ?? '') ||
      _body.text != (_saved?.body ?? '');

  @override
  bool get _dirty =>
      _textEdited ||
      _rating != (_saved?.rating ?? 5) ||
      _spoiler != (_saved?.spoiler ?? false);

  bool get _canSave => _saved == null || _dirty;
  bool get _stale => _writeError == _WriteFailure.changed;
  bool get _busy =>
      _loading || _writing || _publishingRemote || _viewingChapter;

  Future<List<ChapterReview>> _chapters() async {
    final rows = await widget.store.chapterReviews(widget.bookId);
    return rows
        .where((row) => row.bookId == widget.bookId)
        .toList(growable: false);
  }

  Future<void> _comments(ChapterReview item) async {
    if (!_current || _busy || _confirming || item.bookId != widget.bookId) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _viewingChapter = true);
    try {
      await sheet<void>(
        context,
        _ChapterComments(
          store: widget.store,
          community: widget.community,
          bookId: widget.bookId,
          bookTitle: widget.bookTitle,
          chapterIndex: item.chapterIndex,
          chapterTitle: item.chapterTitle,
        ),
      );
      if (!mounted || _closing) return;
      final rows = await _chapters();
      if (mounted && !_closing) setState(() => _chapterReviews = rows);
    } catch (_) {
      if (mounted && _current) notify(context, context.l10n.reviewLoadFailed);
    } finally {
      if (mounted && !_closing) setState(() => _viewingChapter = false);
    }
  }

  @override
  void didUpdateWidget(_BookReviewEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.community, widget.community) ||
        oldWidget.bookTitle != widget.bookTitle) {
      _remoteRequest++;
      _publication++;
      _remoteReviews = const [];
      _publishingRemote = false;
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
    if (_busy || _closing) return;
    if (_stale && (!await _discard() || !_current || _busy)) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final (existing, chapters) = await (
        widget.store.getBookReview(widget.bookId),
        _chapters(),
      ).wait;
      if (!mounted || _closing) return;
      setState(() {
        _saved = existing;
        _rating = existing?.rating ?? 5;
        _headline.text = existing?.headline ?? '';
        _body.text = existing?.body ?? '';
        _spoiler = existing?.spoiler ?? false;
        _textEdited = false;
        _chapterReviews = chapters;
        _writeError = null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || _closing) return;
      // Preserve the draft if a requested conflict reload fails.
      setState(() {
        _loadFailed = !_stale;
        _loading = false;
      });
      if (_stale && _current) notify(context, context.l10n.reviewLoadFailed);
    }
  }

  // Looking up public reviews discloses a private library title. Wait for
  // an explicit lookup or an approved publication before contacting a server.
  Future<void> _loadRemote() async {
    if (_findingReviews ||
        _writing ||
        !_current ||
        _confirming ||
        !_publicAllowed) {
      return;
    }
    final request = ++_remoteRequest;
    final revision = _revision;
    final title = widget.bookTitle.trim().toLowerCase();
    setState(() {
      _findingReviews = true;
      _noReviews = false;
    });
    try {
      final remote = await widget.community.fetchBookReviews(widget.bookTitle);
      if (mounted &&
          !_closing &&
          request == _remoteRequest &&
          revision == _revision) {
        setState(() {
          _remoteReviews = remote
              .where((item) => item.bookTitle.trim().toLowerCase() == title)
              .toList(growable: false);
          _noReviews = _remoteReviews.isEmpty;
        });
      }
    } catch (error) {
      if (mounted &&
          _current &&
          request == _remoteRequest &&
          revision == _revision) {
        final s = context.l10n;
        notify(
          context,
          error is CommunityBackendException
              ? s.communityFailure(error.issue)
              : s.reviewLoadFailed,
        );
      }
    } finally {
      if (mounted && !_closing && request == _remoteRequest) {
        setState(() => _findingReviews = false);
      }
    }
  }

  Future<void> _shareSavedReview(DiscordSharing sharing) async {
    if (!_publicAllowed) return;
    final revision = _revision;
    if (_busy || _confirming || !_current || _saved == null || _stale) return;
    final request = ++_publication;
    final title = widget.bookTitle;
    setState(() => _publishingRemote = true);
    try {
      final saved = await widget.store.getBookReview(widget.bookId);
      if (!mounted ||
          !_current ||
          request != _publication ||
          !identical(widget.community, sharing) ||
          revision != _revision) {
        return;
      }
      if (!saved.sameVersionAs(_saved)) {
        setState(() => _writeError = _WriteFailure.changed);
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
      if (mounted && _current && request == _publication) {
        notify(context, context.l10n.reviewLoadFailed);
      }
    } finally {
      if (mounted && !_closing && request == _publication) {
        setState(() => _publishingRemote = false);
      }
    }
  }

  Future<void> _publishReview() async {
    if (!_publicAllowed) return;
    final revision = _revision;
    if (_busy || _confirming || !_current || _stale) return;
    final review = _currentReview();
    final text = [
      if (review.headline.isNotEmpty) review.headline,
      if (review.body.isNotEmpty) review.body,
    ].join('\n\n');
    if (text.isEmpty) {
      notify(context, context.l10n.reviewPublishEmpty);
      return;
    }
    final request = ++_publication;
    final community = widget.community;
    final store = widget.store;
    final editor = _draft;
    final PublicReviewDraft draft = (
      bookTitle: widget.bookTitle,
      chapterName: null,
      rating: review.rating,
      reviewText: text,
    );
    bool current() =>
        _current &&
        _publicAllowed &&
        !_stale &&
        request == _publication &&
        revision == _revision &&
        identical(widget.community, community) &&
        identical(widget.store, store) &&
        widget.bookId == review.bookId &&
        widget.bookTitle == draft.bookTitle;
    setState(() => _publishingRemote = true);
    try {
      final approved = await _confirmPublication(
        community,
        draft,
        current: () => current() && editor == _draft,
        spoiler: review.spoiler,
        confirm: _confirm,
      );
      if (approved == null || !current() || editor != _draft) return;
      // The public review is the explicitly approved form. Posting must
      // not save it locally or substitute another window's newer text.
      final saved = await store.getBookReview(review.bookId);
      if (!mounted || !current() || _confirming) return;
      if (!saved.sameVersionAs(_saved)) {
        setState(() => _writeError = _WriteFailure.changed);
        return;
      }
      if (editor != _draft) {
        notify(context, context.l10n.reviewPublishFailed);
        return;
      }
      final posted = await approved.publisher.publishBookReview(
        draft,
        approved.token,
      );
      if (!mounted || !current()) return;
      if (posted.bookTitle.trim() != draft.bookTitle.trim() ||
          posted.rating != draft.rating ||
          posted.reviewText != draft.reviewText) {
        notify(context, context.l10n.reviewPublishFailed);
        return;
      }
      setState(() {
        // A lookup started before this publication can still return an
        // older snapshot. Only a new explicit lookup may replace the post.
        _remoteRequest++;
        _findingReviews = false;
        _noReviews = false;
        _remoteReviews = [
          posted,
          for (final item in _remoteReviews)
            if (item.id != posted.id) item,
        ];
      });
      notify(context, context.l10n.reviewPublished);
    } catch (error) {
      if (mounted && current()) {
        final s = context.l10n;
        notify(
          context,
          error is CommunityBackendException
              ? s.communityFailure(error.issue)
              : s.reviewPublishFailed,
        );
      }
    } finally {
      if (mounted && !_closing && request == _publication) {
        setState(() => _publishingRemote = false);
      }
    }
  }

  Future<void> _removeChapter(ChapterReview item) async {
    if (_busy || !_current || !await _delete(item.chapterTitle)) return;
    if (!_current || _busy) return;
    setState(() => _writing = true);
    try {
      await widget.store.changeChapterReview(item, null);
      if (!mounted || _closing) return;
      setState(() {
        _chapterReviews = [
          for (final row in _chapterReviews)
            if (row.chapterIndex != item.chapterIndex) row,
        ];
      });
    } catch (error) {
      if (!mounted || !_current) return;
      final failure = _WriteFailure.from(error, deleting: true);
      notify(context, failure.message(context.l10n));
      if (failure == _WriteFailure.changed) {
        // A chapter conflict should never reload the book form.
        try {
          final chapters = await _chapters();
          if (mounted && !_closing) setState(() => _chapterReviews = chapters);
        } catch (_) {
          if (mounted && _current) {
            notify(context, context.l10n.reviewLoadFailed);
          }
        }
      }
    } finally {
      if (mounted && !_closing) setState(() => _writing = false);
    }
  }

  Future<void> _write({bool delete = false}) async {
    if (_busy || _stale || _confirming || !_current) return;
    if (!delete && !_canSave) return;
    if (delete &&
        (_saved == null || !await _delete(context.l10n.reviewDelete))) {
      return;
    }
    if (!mounted || !_current || _busy || _stale) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _writing = true;
      _writeError = null;
    });
    try {
      await widget.store.changeBookReview(
        _saved,
        delete ? null : _currentReview(),
      );
    } catch (error) {
      if (mounted && !_closing) {
        setState(() {
          _writeError = _WriteFailure.from(error, deleting: delete);
          _writing = false;
        });
      }
      return;
    }
    if (!mounted || _closing) return;
    if (_current) {
      notify(
        context,
        delete ? context.l10n.reviewRemoved : context.l10n.reviewSaved,
      );
    }
    if (delete && _dirty) {
      // Removing an old saved copy did not authorize discarding new edits.
      setState(() {
        _saved = null;
        _textEdited = _textChanged;
        _writing = false;
      });
      return;
    }
    _finish();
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
  Widget build(BuildContext context) => _protected(_content(context));

  Widget _content(BuildContext context) {
    if (_loadFailed) {
      return SingleChildScrollView(
        padding: Space.sheet,
        child: _ReviewLoadError(_load),
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(Space.xl),
        child: Center(child: LoadingSpinner()),
      );
    }
    final impressions = 1 + (_publicAllowed ? _remoteReviews.length : 0);
    return ListView.builder(
      shrinkWrap: true,
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount:
          impressions +
          (_chapterReviews.isEmpty ? 0 : _chapterReviews.length + 1),
      itemBuilder: (context, index) {
        if (index == 0) return _editor(context);
        if (index < impressions) {
          final item = _remoteReviews[index - 1];
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _ReviewBadge(item.rating, community: true),
            title: MetadataLabel(
              item.username.isEmpty ? context.l10n.reader : item.username,
              maxLines: 2,
            ),
            subtitle: Text(item.reviewText),
          );
        }
        if (index == impressions) {
          return SectionHeader(
            context.l10n.reviewImpressions,
            count: _chapterReviews.length,
          );
        }
        final item = _chapterReviews[index - impressions - 1];
        return ListTile(
          key: ValueKey(item.chapterIndex),
          contentPadding: EdgeInsets.zero,
          leading: _ReviewBadge(item.rating),
          title: MetadataLabel(item.chapterTitle, maxLines: 3),
          subtitle: item.note.isEmpty ? null : Text(item.note),
          onTap: _busy ? null : () => _comments(item),
          trailing: IconButton(
            tooltip: context.l10n.reviewDeleteChapter,
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: _busy ? null : () => _removeChapter(item),
          ),
        );
      },
    );
  }

  Widget _editor(BuildContext context) {
    final theme = Theme.of(context);
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(s.reviewBook, style: theme.textTheme.titleLarge),
              ),
            ),
            IconButton(
              tooltip: s.reviewCopy,
              icon: const Icon(Icons.copy_rounded),
              onPressed: _writing ? null : _copy,
            ),
            if (_saved != null)
              IconButton(
                tooltip: s.reviewDelete,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: _busy || _stale ? null : () => _write(delete: true),
              ),
          ],
        ),
        MetadataLabel(
          widget.bookTitle,
          maxLines: 3,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: Space.md),
        _ReviewStars(
          _rating,
          _writing ? null : (rating) => setState(() => _rating = rating),
        ),
        const SizedBox(height: Space.sm),
        TextField(
          controller: _headline,
          enabled: !_writing,
          onChanged: _typing,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            labelText: s.reviewHeadline,
            hintText: s.reviewHeadlineHint,
          ),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: Space.sm),
        TextField(
          controller: _body,
          enabled: !_writing,
          onChanged: _typing,
          enableIMEPersonalizedLearning: false,
          minLines: 3,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: s.reviewNotes,
            hintText: s.reviewNotesHint,
            hintMaxLines: 3,
          ),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(s.reviewSpoilers),
          value: _spoiler,
          onChanged: _writing ? null : (v) => setState(() => _spoiler = v),
        ),
        if (_writing) const LoadingBar(),
        if (_writeError case final failure?) _ReviewWriteError(failure),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            TextButton(
              onPressed: _writing ? null : _leave,
              child: Text(s.cancel),
            ),
            if (_stale)
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _load,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(s.refresh),
              )
            else
              FilledButton.icon(
                onPressed: _busy || !_canSave ? null : () => _write(),
                icon: const Icon(Icons.save_outlined),
                label: Text(s.reviewSave),
              ),
          ],
        ),
        const SizedBox(height: Space.md),
        if (_publicAllowed) ...[
          SectionHeader(
            s.communityReviews,
            icon: Icons.public_rounded,
            count: _remoteReviews.isEmpty ? null : _remoteReviews.length,
          ),
          OutlinedButton.icon(
            onPressed: _busy || _stale ? null : _publishReview,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(s.reviewPublish),
          ),
          if (_publishingRemote) const LoadingBar(),
          if (widget.community case final DiscordSharing sharing
              when _saved?.spoiler == false && !_spoiler)
            ActionTile(
              icon: Icons.share_outlined,
              title: s.discordActivityReview,
              subtitle: s.discordActivitySavedOnly,
              onTap: _busy || _stale ? null : () => _shareSavedReview(sharing),
            ),
          ActionTile(
            icon: Icons.public_rounded,
            title: _findingReviews ? s.reviewLookupLoading : s.reviewLookup,
            subtitle: s.reviewLookupHint,
            onTap: _busy || _findingReviews ? null : _loadRemote,
          ),
          if (_noReviews)
            Semantics(liveRegion: true, child: Text(s.reviewLookupEmpty)),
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
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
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
  if (saved != null &&
      context.mounted &&
      ModalRoute.isCurrentOf(context) != false) {
    notify(
      context,
      saved ? context.l10n.reviewChapterSaved : context.l10n.reviewRemoved,
    );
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

class _ChapterReviewDialogState extends State<_ChapterReviewDialog>
    with _ReviewDraft<_ChapterReviewDialog> {
  final _note = TextEditingController();
  bool _loading = false;
  bool _loadFailed = false;
  ChapterReview? _saved;
  _WriteFailure? _error;
  int _rating = 5;

  @override
  String get _draftTitle => context.l10n.reviewChapter;

  @override
  Object get _draft =>
      (widget.bookId, widget.chapterIndex, _saved, _note.text, _rating);

  @override
  bool get _textChanged => _note.text != (_saved?.note ?? '');

  @override
  bool get _dirty => _textEdited || _rating != (_saved?.rating ?? 5);

  bool get _canSave => _saved == null || _dirty;
  bool get _stale => _error == _WriteFailure.changed;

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
    if (_loading || _writing || _closing) return;
    if (_stale && (!await _discard() || !_current || _loading)) return;
    setState(() {
      _loadFailed = false;
      _loading = true;
    });
    try {
      final review = await widget.store.getChapterReview(
        widget.bookId,
        widget.chapterIndex,
      );
      if (!mounted || _closing) return;
      setState(() {
        _saved = review;
        _note.text = review?.note ?? '';
        _rating = review?.rating ?? 5;
        _textEdited = false;
        _error = null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || _closing) return;
      setState(() {
        _loadFailed = !_stale;
        _loading = false;
      });
      if (_stale && _current) notify(context, context.l10n.reviewLoadFailed);
    }
  }

  Future<void> _write({bool delete = false}) async {
    if (_writing || _loading || _stale || _confirming || !_current) return;
    if (!delete && !_canSave) return;
    if (delete &&
        (_saved == null || !await _delete(context.l10n.reviewDeleteChapter))) {
      return;
    }
    if (!mounted || !_current || _writing || _loading || _stale) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _writing = true;
      _error = null;
    });
    try {
      await widget.store.changeChapterReview(
        _saved,
        delete
            ? null
            : ChapterReview(
                bookId: widget.bookId,
                chapterIndex: widget.chapterIndex,
                chapterTitle: widget.chapterTitle,
                rating: _rating,
                note: _note.text.trim(),
                updatedAt: DateTime.now().toUtc(),
              ),
      );
    } catch (error) {
      if (mounted && !_closing) {
        setState(() {
          _error = _WriteFailure.from(error, deleting: delete);
          _writing = false;
        });
      }
      return;
    }
    if (!mounted || _closing) return;
    if (delete && _dirty) {
      setState(() {
        _saved = null;
        _textEdited = _textChanged;
        _writing = false;
      });
      if (_current) notify(context, context.l10n.reviewRemoved);
      return;
    }
    _finish(!delete);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return _protected(
      AlertDialog(
        scrollable: true,
        insetPadding: MediaQuery.sizeOf(context).width < 400
            ? const EdgeInsets.symmetric(
                horizontal: Space.sm,
                vertical: Space.lg,
              )
            : null,
        title: Text(s.reviewChapter),
        content: _loading
            ? const LoadingBar()
            : _loadFailed
            ? _ReviewLoadError(_load)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MetadataLabel(
                    widget.chapterTitle,
                    maxLines: 3,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: Space.sm),
                  _ReviewStars(
                    _rating,
                    _writing
                        ? null
                        : (rating) => setState(() => _rating = rating),
                    compact: true,
                  ),
                  const SizedBox(height: Space.sm),
                  TextField(
                    controller: _note,
                    enabled: !_writing,
                    onChanged: _typing,
                    enableIMEPersonalizedLearning: false,
                    minLines: 2,
                    maxLines: 5,
                    decoration: InputDecoration(
                      labelText: s.reviewImpression,
                      hintText: s.reviewImpressionHint,
                      hintMaxLines: 3,
                    ),
                  ),
                  if (_writing) const LoadingBar(),
                  if (_error case final failure?) ...[
                    const SizedBox(height: Space.sm),
                    _ReviewWriteError(failure),
                    TextButton.icon(
                      onPressed: () => copyText(
                        context,
                        [
                          s.reviewShareTitle(widget.chapterTitle, _rating),
                          if (_note.text.isNotEmpty) _note.text,
                        ].join('\n'),
                        success: s.reviewCopied,
                        onFailure: () => notify(context, s.reviewCopyFailed),
                      ),
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(s.reviewCopy),
                    ),
                  ],
                ],
              ),
        actions: [
          if (_saved != null && !_stale && !_loading)
            TextButton(
              onPressed: _writing ? null : () => _write(delete: true),
              child: Text(s.delete),
            ),
          TextButton(
            onPressed: _writing ? null : _leave,
            child: Text(s.cancel),
          ),
          if (!_loading && !_loadFailed)
            FilledButton(
              onPressed: _writing || (!_stale && !_canSave)
                  ? null
                  : _stale
                  ? _load
                  : () => _write(),
              child: Text(_stale ? s.refresh : s.save),
            ),
        ],
      ),
    );
  }
}

Future<void> showChapterComments(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  required int chapterIndex,
  required String chapterTitle,
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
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

class _ChapterCommentsState extends State<_ChapterComments>
    with _ReviewPrivacy<_ChapterComments> {
  late Future<ChapterReview?> _local = _read();
  bool _busy = false;
  bool _editing = false;
  List<RemoteChapterReviewItem>? _remote;

  bool get _current => mounted && ModalRoute.isCurrentOf(context) == true;

  Future<ChapterReview?> _read() =>
      widget.store.getChapterReview(widget.bookId, widget.chapterIndex);

  void _reload() {
    final next = _read();
    setState(() {
      _local = next;
    });
  }

  Future<void> _write() async {
    if (_busy || _editing || !_current) return;
    _editing = true;
    try {
      await showChapterReviewDialog(
        context,
        bookId: widget.bookId,
        chapterIndex: widget.chapterIndex,
        chapterTitle: widget.chapterTitle,
        store: widget.store,
      );
    } finally {
      _editing = false;
      if (_current) _reload();
    }
  }

  Future<void> _community({ChapterReview? publish}) async {
    if (_busy || _editing || !_current || !_publicAllowed) return;
    final revision = _revision;
    setState(() => _busy = true);
    final local = _local;
    final owner = widget;
    final community = owner.community;
    bool current() =>
        _current &&
        _publicAllowed &&
        revision == _revision &&
        identical(community, widget.community) &&
        identical(owner.store, widget.store) &&
        owner.bookId == widget.bookId &&
        owner.chapterIndex == widget.chapterIndex &&
        owner.bookTitle == widget.bookTitle &&
        owner.chapterTitle == widget.chapterTitle;
    try {
      final s = context.l10n;
      if (publish != null) {
        if (publish.bookId != owner.bookId ||
            publish.chapterIndex != owner.chapterIndex ||
            publish.chapterTitle.trim() != owner.chapterTitle.trim()) {
          _reload();
          notify(context, s.reviewChanged);
          return;
        }
        final PublicReviewDraft draft = (
          bookTitle: owner.bookTitle,
          chapterName: owner.chapterTitle,
          rating: publish.rating,
          reviewText: publish.note,
        );
        bool unchanged() => current() && identical(_local, local);
        final approved = await _confirmPublication(
          community,
          draft,
          current: unchanged,
        );
        if (approved == null || !unchanged()) return;
        final saved = await _read();
        if (!mounted || !unchanged()) return;
        if (saved == null || !saved.sameVersionAs(publish)) {
          _reload();
          notify(context, context.l10n.reviewChanged);
          return;
        }
        final posted = await approved.publisher.publishChapterReview(
          draft,
          approved.token,
        );
        if (!mounted || !unchanged()) return;
        if (posted.bookTitle.trim() != draft.bookTitle.trim() ||
            posted.chapterName.trim() != owner.chapterTitle.trim() ||
            posted.rating != draft.rating ||
            posted.reviewText != draft.reviewText) {
          notify(context, context.l10n.reviewPublishFailed);
          return;
        }
        setState(
          () => _remote = [
            posted,
            for (final item in _remote ?? const <RemoteChapterReviewItem>[])
              if (item.id != posted.id) item,
          ],
        );
        notify(context, context.l10n.reviewPublished);
      } else {
        final approved = await confirmReaderAction(
          context,
          s.readerLoadComments,
          [s.readerFetchConsent, owner.bookTitle].join('\n\n'),
          action: s.readerLoadComments,
        );
        if (!mounted || !approved || !current()) return;
        final items = await community.fetchChapterReviews(owner.bookTitle);
        if (!mounted || !current()) return;
        final title = owner.bookTitle.trim().toLowerCase();
        setState(
          () => _remote = [
            for (final item in items)
              if (item.chapterName.trim() == owner.chapterTitle.trim() &&
                  item.bookTitle.trim().toLowerCase() == title)
                item,
          ],
        );
      }
    } catch (error) {
      if (!mounted || !current()) return;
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
    final remote = _publicAllowed ? _remote : null;
    return ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      itemCount: 1 + (remote?.length ?? 0),
      itemBuilder: (context, index) {
        if (index > 0) {
          final review = remote![index - 1];
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _ReviewBadge(review.rating, community: true),
            title: MetadataLabel(
              review.username.isEmpty ? s.community : review.username,
              maxLines: 2,
            ),
            subtitle: Text(review.reviewText),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                s.reviewImpressions,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            MetadataLabel(widget.bookTitle, maxLines: 2),
            MetadataLabel(widget.chapterTitle, maxLines: 3),
            const SizedBox(height: Space.md),
            FutureBuilder<ChapterReview?>(
              future: _local,
              builder: (context, snapshot) {
                final loaded = snapshot.connectionState == ConnectionState.done;
                final mine = loaded ? snapshot.data : null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!loaded)
                      const LoadingBar()
                    else if (snapshot.hasError)
                      _ReviewLoadError(_reload)
                    else ...[
                      if (mine != null)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: _ReviewBadge(mine.rating),
                          title: Text(s.reviewYours),
                          subtitle: mine.note.isEmpty ? null : Text(mine.note),
                        ),
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : _write,
                        icon: Icon(
                          mine == null ? Icons.add : Icons.edit_outlined,
                        ),
                        label: Text(
                          mine == null ? s.reviewWrite : s.reviewEdit,
                        ),
                      ),
                    ],
                    const SizedBox(height: Space.md),
                    if (_publicAllowed) ...[
                      SectionHeader(
                        s.communityReviews,
                        icon: Icons.public_rounded,
                        count: remote?.length,
                      ),
                      if (mine != null && mine.note.trim().isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _community(publish: mine),
                          icon: const Icon(Icons.cloud_upload_outlined),
                          label: Text(s.reviewPublish),
                        ),
                    ],
                  ],
                );
              },
            ),
            if (_publicAllowed)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _community(),
                icon: const Icon(Icons.forum_outlined),
                label: Text(s.readerLoadComments),
              ),
            if (_busy) const LoadingBar(),
            if (remote != null && remote.isEmpty)
              Semantics(liveRegion: true, child: Text(s.reviewLookupEmpty)),
          ],
        );
      },
    );
  }
}
