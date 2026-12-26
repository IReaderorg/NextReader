part of 'leaderboard_profile_page.dart';

/// A saved URL never starts a request by itself. Each approval belongs to
/// one signed-in profile and one foreground session.
class _ProfileImage extends StatefulWidget {
  const _ProfileImage({
    required this.profile,
    required this.repository,
    this.foreground,
  });

  final CloudProfile profile;
  final CommunityRepository repository;
  final Widget? foreground;

  bool get cover => foreground != null;
  String get url => cover ? profile.coverUrl : profile.avatarUrl;

  @override
  State<_ProfileImage> createState() => _ProfileImageState();
}

class _ProfileImageState extends State<_ProfileImage> {
  Uint8List? _image;
  bool _incognito = false;
  bool _loading = false;
  int _revision = 0;
  SecurityController? _security;
  int? _session;
  int? _artRevision;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    _incognito = ReadingScope.maybeOf(context)?.incognito == true;
    if (!identical(_security, security) ||
        _session != security?.coverSession ||
        _artRevision != security?.artRevision ||
        _incognito ||
        security?.sealed == true) {
      _forget();
      _security = security;
      _session = security?.coverSession;
      _artRevision = security?.artRevision;
    }
  }

  @override
  void didUpdateWidget(_ProfileImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.profile.id != oldWidget.profile.id ||
        widget.url != oldWidget.url ||
        !identical(widget.repository, oldWidget.repository)) {
      _forget();
    }
  }

  void _forget() {
    _revision++;
    _loading = false;
    final bytes = _image;
    _image = null;
    if (bytes != null) unawaited(_provider(bytes).evict());
  }

  ImageProvider _provider(Uint8List bytes) => ResizeImage(
    MemoryImage(bytes),
    width: widget.cover ? 1440 : 224,
    height: widget.cover ? 1440 : 224,
    policy: ResizeImagePolicy.fit,
  );

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  Future<void> _load(
    ProfileActivity activity,
    String host,
    String label,
  ) async {
    if (_loading || _incognito || _security?.sealed == true) return;
    final revision = _revision;
    final route = ModalRoute.of(context);
    bool active() =>
        mounted &&
        revision == _revision &&
        _security?.sealed != true &&
        _session == _security?.coverSession &&
        _artRevision == _security?.artRevision &&
        route?.isCurrent == true;
    if (!active()) return;
    final s = context.l10n;
    try {
      final approved = await confirmReaderAction(
        context,
        label,
        s.profileAvatarNotice(host),
        action: label,
      );
      if (!approved || !active()) return;
      setState(() => _loading = true);
      final load = widget.cover ? activity.cover : activity.avatar;
      final bytes = await load(widget.profile.id, widget.url, approved: true);
      if (active()) _image = bytes;
    } catch (error) {
      if (mounted && active()) {
        notify(context, context.l10n.communityFailure(communityIssue(error)));
      }
    } finally {
      if (mounted && revision == _revision && _loading) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final activity = switch (widget.repository) {
      ProfileActivity service => service,
      _ => null,
    };
    final host = Uri.tryParse(widget.url)?.host ?? '';
    final label = widget.cover ? s.profileMediaLoadCover : s.profileLoadAvatar;
    final image = _image;
    final button =
        activity != null &&
            host.isNotEmpty &&
            !_incognito &&
            _security?.sealed != true &&
            image == null
        ? IconButton.filledTonal(
            tooltip: label,
            onPressed: _loading ? null : () => _load(activity, host, label),
            icon: _loading
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(),
                  )
                : Icon(
                    widget.cover
                        ? Icons.panorama_outlined
                        : Icons.account_circle_outlined,
                  ),
          )
        : null;
    if (widget.foreground case final content?) {
      if (button == null && image == null) return content;
      return Stack(
        fit: StackFit.passthrough,
        children: [
          if (image != null)
            Positioned.fill(
              child: Image(
                image: _provider(image),
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          if (image != null)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      colors.primary.withValues(alpha: .74),
                      colors.primary.withValues(alpha: .96),
                    ],
                  ),
                ),
              ),
            ),
          KeyedSubtree(key: const ValueKey('profile-content'), child: content),
          if (button != null)
            PositionedDirectional(top: Space.sm, end: Space.md, child: button),
        ],
      );
    }
    final name = s.accountName(widget.profile);
    final fallback = CircleAvatar(
      radius: 28,
      backgroundColor: colors.primary,
      foregroundColor: colors.onPrimary,
      child:
          button ??
          Text(
            name.characters.first.toUpperCase(),
            style: Theme.of(context).textTheme.displaySmall?.copyWith(
              color: colors.onPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
    );
    if (image == null) return fallback;
    return ClipOval(
      child: Image(
        image: _provider(image),
        width: 56,
        height: 56,
        fit: BoxFit.cover,
        semanticLabel: name,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _ProfileFavorites extends StatefulWidget {
  const _ProfileFavorites({
    super.key,
    required this.library,
    required this.username,
    required this.repository,
  });
  final LibraryRepository library;
  final String username;
  final CommunityRepository repository;

  @override
  State<_ProfileFavorites> createState() => _ProfileFavoritesState();
}

class _ProfileFavoritesState extends State<_ProfileFavorites> {
  late Future<List<Book>> _books = _load();

  Future<List<Book>> _load() async {
    final results = await widget.library.queryShelf(
      ShelfView(filters: const {ShelfRule.favorites: true}),
      limit: 12,
    );
    return results.items;
  }

  Future<void> _open(LinkedLibrary library, int id) async {
    final settings = ReadingScope.maybeOf(context);
    if (settings == null) return;
    await openBookById(
      context,
      library: library,
      id: id,
      current: () => mounted && ModalRoute.isCurrentOf(context) == true,
      open: (book, _) async {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                BookPage(book: book, library: library, settings: settings),
          ),
        );
        if (mounted) setState(() => _books = _load());
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final library = widget.library;
    final canOpen = ReadingScope.maybeOf(context) != null;
    return FutureBuilder<List<Book>>(
      future: _books,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ListTile(
            title: Text(s.shelfLoadFailed),
            trailing: TextButton(
              onPressed: () => setState(() => _books = _load()),
              child: Text(s.retry),
            ),
          );
        }
        final books = snapshot.data;
        if (books == null || books.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(s.profileLocalFavorites, icon: Icons.favorite_border),
            if (widget.repository case final DiscordSharing sharing)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.share_outlined),
                  label: Text(s.discordActivityFavorites),
                  onPressed: () => shareDiscordActivity(
                    context,
                    sharing: sharing,
                    kind: 'favorites',
                    username: widget.username,
                    titles: [for (final book in books.take(5)) book.title],
                  ),
                ),
              ),
            SizedBox(
              height: 150 + MediaQuery.textScalerOf(context).scale(44),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: books.length,
                separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                itemBuilder: (_, index) {
                  final book = books[index];
                  return SizedBox(
                    width: 100,
                    child: InkWell(
                      onTap: canOpen && library is LinkedLibrary
                          ? () => _open(library, book.id)
                          : null,
                      child: Column(
                        children: [
                          Expanded(
                            child: Center(
                              child: BookCover(
                                book: book,
                                library: library,
                                width: 88,
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.xs),
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: Space.lg),
          ],
        );
      },
    );
  }
}

class _ProfileSocial extends StatefulWidget {
  const _ProfileSocial({
    super.key,
    required this.profileId,
    required this.activity,
    required this.onChanged,
  });
  final ValueChanged<ProfileSocial?> onChanged;
  final String profileId;
  final ProfileActivity activity;

  @override
  State<_ProfileSocial> createState() => _ProfileSocialState();
}

class _ProfileSocialState extends State<_ProfileSocial> {
  static const _window = 8;
  int _commentStart = 0;
  bool _busy = false;
  bool _private = false;
  int _revision = 0;
  int? _session;
  CommunityIssue? _error;
  ProfileSocial? _data;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final hidden = security?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    if (_session != security?.coverSession || hidden != _private) {
      _revision++;
      _session = security?.coverSession;
      _private = hidden;
      _busy = false;
      _data = null;
      _error = null;
    }
  }

  Future<void> _load() async {
    if (_busy || _private) return;
    final revision = ++_revision;
    final profileId = widget.profileId;
    final activity = widget.activity;
    bool current() => mounted &&
        revision == _revision &&
        profileId == widget.profileId &&
        identical(activity, widget.activity);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await activity.social(profileId);
      if (!current()) return;
      setState(() {
        _data = data;
        _commentStart = 0;
      });
      widget.onChanged(data);
    } catch (error) {
      if (current()) {
        widget.onChanged(null);
        setState(() {
          _data = null;
          _error = communityIssue(error);
        });
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _comment() async {
    if (_private || _busy) return;
    final revision = _revision;
    final profileId = widget.profileId;
    final activity = widget.activity;
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool active() => mounted &&
        !_private &&
        revision == _revision &&
        identical(activity, widget.activity) &&
        profileId == widget.profileId &&
        security?.sealed != true &&
        session == security?.coverSession &&
        ReadingScope.maybeOf(context)?.incognito != true;
    final result = await showInputPrompt(
      context,
      title: s.profileComment,
      hint: s.profileCommentAudience,
      action: s.continueAction,
      fields: [PromptField('profile-comment', s.profileComment, lines: 4)],
      submit: (values) async {
        if (active()) {
          final approved = await confirmReaderAction(
            context,
            s.profileComment,
            [s.profileCommentAudience, values.single].join('\n\n'),
            action: s.profilePost,
          );
          if (!approved) throw const _ResumeProfileDraft();
        }
        if (!active()) {
          throw const CommunityBackendException(
            CommunityIssue.stale,
            operation: 'post_profile_comment',
          );
        }
        await activity.postComment(
          profileId,
          values.single,
          approved: true,
        );
      },
      errorText: _profileDraftError,
    );
    if (active() && result != null) {
      notify(context, s.profilePosted);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_private) return const SizedBox.shrink();
    final s = context.l10n;
    final data = _data;
    String count(int value) => value >= 1000
        ? s.profileCountLimit(s.formatNumber(value))
        : s.formatNumber(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          children: [
            ActionTile(
              icon: Icons.forum_outlined,
              title: s.profileMediaSocial,
              subtitle: _error == null
                  ? _busy
                        ? s.loading
                        : data == null
                        ? s.profileMediaSocialRequest
                        : s.refresh
                  : s.communityFailure(_error!),
              onTap: _busy ? null : _load,
            ),
            if (data != null) ...[
              if (data.followers != null || data.following != null)
                Padding(
                  padding: const EdgeInsets.all(Space.sm),
                  child: Wrap(
                    spacing: Space.sm,
                    children: [
                      if (data.followers case final value?)
                        Chip(label: Text(s.profileFollowers(count(value)))),
                      if (data.following case final value?)
                        Chip(label: Text(s.profileFollowing(count(value)))),
                    ],
                  ),
                ),
              if (data.recentActivity case final items?)
                _RecentActivity(items: items),
              if (data.comments case final comments?) ...[
                SectionHeader(
                  s.profileMediaComments,
                  icon: Icons.forum_outlined,
                ),
                if (comments.length > _window)
                  Row(
                    children: [
                      IconButton(
                        tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                        onPressed: _commentStart == 0
                            ? null
                            : () => setState(() => _commentStart -= _window),
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            MaterialLocalizations.of(context).pageRowsInfoTitle(
                              _commentStart + 1,
                              (_commentStart + _window).clamp(0, comments.length),
                              comments.length,
                              false,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                        onPressed: _commentStart + _window >= comments.length
                            ? null
                            : () => setState(() => _commentStart += _window),
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ],
                  ),
                for (final comment in comments.skip(_commentStart).take(_window))
                  ListTile(
                    title: Text(
                      _rankName(s, comment.author, comment.own),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(comment.text),
                        if (comment.createdAt.isNotEmpty)
                          Text(
                            _calendarDate(context, comment.createdAt),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                      ],
                    ),
                    trailing: comment.likes == 0
                        ? null
                        : Chip(
                            avatar: const Icon(
                              Icons.favorite_outline,
                              size: 16,
                            ),
                            label: Text(s.formatNumber(comment.likes)),
                          ),
                  ),
                if (comments.isEmpty)
                  ListTile(title: Text(s.profileNoComments)),
                ActionTile(
                  icon: Icons.add_comment_outlined,
                  title: s.profileComment,
                  onTap: _busy ? null : _comment,
                ),
              ] else
                ListTile(title: Text(s.profileCommentsUnavailable)),
            ],
          ],
        ),
        const SizedBox(height: Space.lg),
      ],
    );
  }
}

class _RecentActivity extends StatelessWidget {
  const _RecentActivity({required this.items});
  final List<ProfileActivityItem> items;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: Space.md,
      vertical: Space.sm,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          context.l10n.profileMediaRecent,
          icon: Icons.history_rounded,
        ),
        if (items.isEmpty) Text(context.l10n.profileActivityEmpty),
        for (final item in items.take(12))
          _ActivityRow(key: ValueKey(item.id), item: item),
      ],
    ),
  );
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({super.key, required this.item});
  final ProfileActivityItem item;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (label, icon, accent) = switch (item.activityType) {
      'ACHIEVEMENT' => (
        s.profileMediaUnlocked,
        Icons.emoji_events_outlined,
        colors.primary,
      ),
      'REVIEW' => (s.profileMediaReviewed, Icons.star_outline, colors.tertiary),
      'VOTE' => (
        s.profileMediaVoted,
        Icons.how_to_vote_outlined,
        colors.secondary,
      ),
      'READING' => (s.reading, Icons.menu_book_outlined, colors.primary),
      _ => (s.readingActivity, Icons.history_rounded, colors.secondary),
    };
    final book = item.bookTitle?.trim() ?? '';
    final description = item.description.trim();
    final title = description.isEmpty ? label : description;
    final chapter = item.chapterNumber;
    final details = [
      if (book.isNotEmpty && !title.contains(book)) book,
      if (chapter != null) s.profileMediaChapter(s.formatNumber(chapter)),
      if (item.createdAt.isNotEmpty) _calendarDate(context, item.createdAt),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(Space.md),
        ),
        child: Row(
          children: [
            Container(width: 4, height: 48, color: accent),
            const SizedBox(width: Space.sm),
            CircleAvatar(
              radius: 20,
              backgroundColor: accent.withValues(alpha: .12),
              foregroundColor: accent,
              child: Icon(
                icon,
                size: 20,
                semanticLabel: title == label ? null : label,
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  end: Space.sm,
                  top: Space.sm,
                  bottom: Space.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    if (details.isNotEmpty)
                      Text(
                        details.reduce(s.communityPair),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
