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
  final _scroll = ScrollController(keepScrollOffset: false);
  final _edges = ValueNotifier((before: false, after: false));
  int? _opening;

  @override
  void dispose() {
    _scroll.dispose();
    _edges.dispose();
    super.dispose();
  }

  bool _track(ScrollMetrics metrics) {
    _edges.value = (before: metrics.extentBefore > 0, after: metrics.extentAfter > 0);
    return false;
  }

  void _move(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final next = (position.pixels + direction * position.viewportDimension)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (MediaQuery.disableAnimationsOf(context) ||
        ReadingScope.maybeOf(context)?.reduceMotion == true) {
      _scroll.jumpTo(next);
    } else {
      unawaited(_scroll.animateTo(
        next,
        duration: kThemeAnimationDuration,
        curve: Curves.easeOutCubic,
      ));
    }
  }

  Future<List<Book>> _load() async {
    final results = await widget.library.queryShelf(
      ShelfView(filters: const {ShelfRule.favorites: true}),
      limit: 12,
    );
    return results.items;
  }

  Future<void> _open(LinkedLibrary library, int id) async {
    final settings = ReadingScope.maybeOf(context);
    if (settings == null || settings.incognito || _opening != null) return;
    final repository = widget.repository;
    setState(() => _opening = id);
    try {
      await openBookById(
        context,
        library: library,
        id: id,
        current: () =>
            mounted &&
            identical(library, widget.library) &&
            identical(repository, widget.repository) &&
            identical(settings, ReadingScope.maybeOf(context)) &&
            !settings.incognito &&
            ModalRoute.isCurrentOf(context) == true,
        open: (book, current) async {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  BookPage(book: book, library: library, settings: settings),
            ),
          );
          if (current()) setState(() => _books = _load());
        },
      );
    } finally {
      if (mounted) setState(() => _opening = null);
    }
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
        if (books == null) return LinearProgressIndicator(semanticsLabel: s.loading);
        if (books.isEmpty) return const SizedBox.shrink();
        final ready = _opening == null &&
            snapshot.connectionState == ConnectionState.done;
        final labels = MaterialLocalizations.of(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(s.profileLocalFavorites, icon: Icons.favorite_border),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.repository case final DiscordSharing sharing)
                  TextButton.icon(
                  icon: const Icon(Icons.share_outlined),
                  label: Text(s.discordActivityFavorites),
                  onPressed: !ready ? null : () => shareDiscordActivity(
                    context,
                    sharing: sharing,
                    kind: 'favorites',
                    username: widget.username,
                    titles: [for (final book in books.take(5)) book.title],
                  ),
                  ),
                ValueListenableBuilder<({bool before, bool after})>(
                  valueListenable: _edges,
                  builder: (_, edges, _) => !edges.before && !edges.after
                      ? const SizedBox.shrink()
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: labels.previousPageTooltip,
                              onPressed: edges.before ? () => _move(-1) : null,
                              icon: const Icon(Icons.chevron_left_rounded),
                            ),
                            IconButton(
                              tooltip: labels.nextPageTooltip,
                              onPressed: edges.after ? () => _move(1) : null,
                              icon: const Icon(Icons.chevron_right_rounded),
                            ),
                          ],
                        ),
                ),
              ],
            ),
            if (!ready) LinearProgressIndicator(semanticsLabel: s.loading),
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (event) => _track(event.metrics),
              child: NotificationListener<ScrollNotification>(
                onNotification: (event) => _track(event.metrics),
                child: SizedBox(
                  height: 150 + MediaQuery.textScalerOf(context).scale(44),
                  child: ListView.separated(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                itemCount: books.length,
                separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                itemBuilder: (_, index) {
                  final book = books[index];
                  return SizedBox(
                    key: ValueKey(book.id),
                    width: MediaQuery.textScalerOf(context).scale(100).clamp(100.0, 172.0).toDouble(),
                    child: InkWell(
                      onTap: ready && canOpen && library is LinkedLibrary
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
              ),
            ),
            const SizedBox(height: Space.lg),
          ],
        );
      },
    );
  }
}

// Kept by the profile route only while the same account and privacy scope last.
class _ProfileDiscussion {
  final anchor = GlobalKey();
  final scrollKey = Object();
  String? owner;
  ProfileSocial? data;
  String query = '';
  String draft = '';
  int start = 0;
  bool composing = false;
  CommunityIssue? postError;
}

class _ProfileSocial extends StatefulWidget {
  const _ProfileSocial({
    super.key,
    required this.profile,
    required this.discussion,
    required this.activity,
    required this.enabled,
    required this.current,
    required this.onChanged,
    required this.onInvalid,
    required this.post,
  });
  final CloudProfile profile;
  final _ProfileDiscussion discussion;
  final ProfileActivity activity;
  final bool enabled;
  final bool Function() current;
  final VoidCallback onChanged;
  final ValueChanged<CommunityIssue> onInvalid;
  final Future<void> Function(String) post;

  @override
  State<_ProfileSocial> createState() => _ProfileSocialState();
}

class _ProfileSocialState extends State<_ProfileSocial> {
  static const _window = 8;
  _ProfileDiscussion get _view => widget.discussion;
  late final _search = TextEditingController(text: _view.query);
  ModalRoute<dynamic>? _review;
  bool _busy = false;
  CommunityIssue? _error;

  @override
  void dispose() {
    _search.dispose();
    final review = _review;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
    super.dispose();
  }

  bool get _active => mounted &&
      widget.current() &&
      SecurityScope.maybeOf(context)?.sealed != true &&
      ReadingScope.maybeOf(context)?.incognito != true;

  bool _invalid(CommunityIssue issue) {
    if (issue != CommunityIssue.signedOut &&
        issue != CommunityIssue.stale &&
        issue != CommunityIssue.credentials) {
      return false;
    }
    widget.onInvalid(issue);
    return true;
  }

  List<ProfileComment> _matches(List<ProfileComment> comments) {
    final query = _view.query.trim().toLowerCase();
    if (query.isEmpty) return comments;
    return comments.where((comment) =>
        comment.author.toLowerCase().contains(query) ||
        comment.text.toLowerCase().contains(query)).toList(growable: false);
  }

  Future<void> _load() async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.activity.social(widget.profile.id);
      if (!_active) return;
      final length = _matches(data.comments ?? const []).length;
      setState(() {
        _view.data = data;
        if (_view.start >= length) {
          _view.start = length == 0 ? 0 : (length - 1) ~/ _window * _window;
        }
      });
      widget.onChanged();
    } catch (error) {
      if (!_active) return;
      final issue = communityIssue(error);
      if (_invalid(issue)) return;
      if (issue != CommunityIssue.unavailable &&
          issue != CommunityIssue.busy &&
          issue != CommunityIssue.timeout) {
        _view.data = null;
        widget.onChanged();
      }
      setState(() => _error = issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _comment() async {
    if (_busy || !widget.enabled || !_active) return;
    final text = _view.draft;
    if (text.trim().isEmpty || _view.data?.comments == null) return;
    final s = context.l10n;
    final profile = widget.profile;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    setState(() => _busy = true);
    try {
      final approved = await confirmReaderAction(
        context,
        s.profileComment,
        [
          profile.username.isEmpty ? s.accountName(profile) : profile.username,
          s.profileCommentAudience,
          text,
        ].join('\n\n'),
        action: s.profilePost,
        onRoute: (route) => _review = route,
      );
      _review = null;
      if (!approved ||
          !_active ||
          !widget.enabled ||
          !identical(profile, widget.profile) ||
          _view.draft != text ||
          session != security?.coverSession ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      await widget.post(text);
      if (!_active) return;
      setState(() {
        _view.draft = '';
        _view.composing = false;
        _view.postError = null;
      });
      notify(context, context.l10n.profilePosted);
    } catch (error) {
      if (!_active) return;
      final issue = communityIssue(error);
      if (!_invalid(issue)) setState(() => _view.postError = issue);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (_active && ModalRoute.isCurrentOf(context) == true) {
      await _load();
    }
  }

  void _filter(String value) => setState(() {
    _view.query = value;
    _view.start = 0;
  });

  Widget _composer(AppStrings s, bool enabled) {
    if (!_view.composing) {
      return ActionTile(
        icon: Icons.add_comment_outlined,
        title: s.profileComment,
        onTap: enabled ? () => setState(() => _view.composing = true) : null,
      );
    }
    final issue = _view.postError;
    return StatisticsDraftGuard<void>(
      dirty: _view.draft.isNotEmpty,
      busy: _busy,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.profileCommentAudience),
            const SizedBox(height: Space.sm),
            TextFormField(
              key: const ValueKey('profile-comment'),
              initialValue: _view.draft,
              autofocus: _view.draft.isEmpty,
              minLines: 2,
              maxLines: 5,
              readOnly: !enabled,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(labelText: s.profileComment),
              onChanged: (value) => setState(() {
                _view.draft = value;
                _view.postError = null;
              }),
            ),
            if (issue != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  [
                    s.communityFailure(issue),
                    if (issue == CommunityIssue.timeout ||
                        issue == CommunityIssue.unavailable ||
                        issue == CommunityIssue.invalidResponse)
                      s.libraryCareCommentRetry,
                  ].join('\n'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              children: [
                if (_view.draft.isEmpty)
                  TextButton(
                    onPressed: enabled
                        ? () => setState(() => _view.composing = false)
                        : null,
                    child: Text(s.cancel),
                  ),
                FilledButton(
                  onPressed: enabled && _view.draft.trim().isNotEmpty
                      ? _comment
                      : null,
                  child: Text(s.continueAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final data = _view.data;
    final comments = _matches(data?.comments ?? const []);
    final enabled = widget.enabled && !_busy;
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
              onTap: enabled ? _load : null,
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
              if (data.comments case final loaded?) ...[
                SectionHeader(
                  s.profileMediaComments,
                  icon: Icons.forum_outlined,
                  count: loaded.length,
                ),
                _composer(s, enabled),
                if (loaded.length > _window || _view.query.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(Space.sm),
                    child: TextField(
                      controller: _search,
                      onChanged: _filter,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        labelText: s.libraryCareCommentSearch,
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _view.query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: s.clearSearch,
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _search.clear();
                                  _filter('');
                                },
                              ),
                      ),
                    ),
                  ),
                if (comments.length > _window)
                  Row(
                    children: [
                      IconButton(
                        tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                        onPressed: _view.start == 0
                            ? null
                            : () => setState(() => _view.start -= _window),
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            MaterialLocalizations.of(context).pageRowsInfoTitle(
                              _view.start + 1,
                              (_view.start + _window).clamp(0, comments.length),
                              comments.length,
                              false,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                        onPressed: _view.start + _window >= comments.length
                            ? null
                            : () => setState(() => _view.start += _window),
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ],
                  ),
                for (final comment in comments.skip(_view.start).take(_window))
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
                        if (comment.likes > 0)
                          Text(
                            s.libraryCareCommentLikes(comment.likes),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                      ],
                    ),
                  ),
                if (comments.isEmpty)
                  ListTile(
                    title: Text(loaded.isEmpty
                        ? s.profileNoComments
                        : s.libraryCareCommentEmpty),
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

class _RecentActivity extends StatefulWidget {
  const _RecentActivity({required this.items});
  final List<ProfileActivityItem> items;

  @override
  State<_RecentActivity> createState() => _RecentActivityState();
}

class _RecentActivityState extends State<_RecentActivity> {
  static const _window = 12;
  int _start = 0;

  @override
  void didUpdateWidget(_RecentActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.items, oldWidget.items) || _start == 0) return;
    final anchor = oldWidget.items[_start].id;
    final index = widget.items.indexWhere((item) => item.id == anchor);
    _start = index < 0 ? 0 : (index ~/ _window) * _window;
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final labels = MaterialLocalizations.of(context);
    return Padding(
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
        if (items.length > _window)
          Row(
            children: [
              IconButton(
                tooltip: labels.previousPageTooltip,
                onPressed: _start == 0
                    ? null
                    : () => setState(() => _start -= _window),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    labels.pageRowsInfoTitle(
                      _start + 1,
                      (_start + _window).clamp(0, items.length),
                      items.length,
                      false,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              IconButton(
                tooltip: labels.nextPageTooltip,
                onPressed: _start + _window >= items.length
                    ? null
                    : () => setState(() => _start += _window),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        for (final item in items.skip(_start).take(_window))
          _ActivityRow(key: ValueKey(item.id), item: item),
      ],
    ),
  );
  }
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
                      style: theme.textTheme.titleSmall,
                    ),
                    if (details.isNotEmpty)
                      Text(
                        details.reduce(s.communityPair),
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
