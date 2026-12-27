part of 'leaderboard_profile_page.dart';

/// A saved URL never starts a request by itself. Each approval belongs to
/// one signed-in profile and one foreground session.
class _ProfileImage extends StatefulWidget {
  const _ProfileImage({
    required this.profile,
    required this.repository,
    required this.verify,
    this.foreground,
  });

  final CloudProfile profile;
  final CommunityRepository repository;
  final _VerifyReader verify;
  final Widget? foreground;

  bool get cover => foreground != null;
  String get url => cover ? profile.coverUrl : profile.avatarUrl;

  @override
  State<_ProfileImage> createState() => _ProfileImageState();
}

class _ProfileImageState extends State<_ProfileImage> {
  Uint8List? _image;
  ModalRoute<dynamic>? _review;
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
    final review = _review;
    _review = null;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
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
        onRoute: (route) => _review = route,
      );
      if (revision == _revision) _review = null;
      if (!approved || !active()) return;
      setState(() => _loading = true);
      await widget.verify(active);
      if (!active()) return;
      final load = widget.cover ? activity.cover : activity.avatar;
      final bytes = await load(widget.profile.id, widget.url, approved: true);
      if (!active()) return;
      await widget.verify(active);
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
  static const _pageSize = 12;
  final _scroll = ScrollController(keepScrollOffset: false);
  final _edges = ValueNotifier((before: false, after: false));
  Record? _privacy;
  int _revision = 0;
  List<int> _ids = const [];
  List<Book> _books = const [];
  List<String> _shareTitles = const [];
  int _offset = 0;
  Object _page = Object();
  int? _opening;
  bool _loading = false;
  int? _retryOffset;
  bool _changed = false;

  Record? _scope() {
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (security?.sealed == true || reading?.incognito == true) return null;
    return (security, security?.coverSession, reading);
  }

  bool _current(int revision) =>
      mounted &&
      _revision == revision &&
      _privacy != null &&
      _privacy == _scope();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = _scope();
    if (_privacy != scope) {
      _privacy = scope;
      _reset();
    }
  }

  @override
  void didUpdateWidget(_ProfileFavorites oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.library, widget.library) ||
        !identical(oldWidget.repository, widget.repository) ||
        oldWidget.username != widget.username) {
      _reset();
    }
  }

  void _reset() {
    _revision++;
    _opening = null;
    _ids = const [];
    _books = const [];
    _shareTitles = const [];
    _offset = 0;
    _page = Object();
    _loading = _privacy != null;
    _retryOffset = null;
    _changed = false;
    if (_loading) unawaited(_load(_revision, 0, refresh: true));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _edges.dispose();
    super.dispose();
  }

  bool _track(ScrollMetrics metrics) {
    _edges.value = (
      before: metrics.extentBefore > 0,
      after: metrics.extentAfter > 0,
    );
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
      unawaited(
        _scroll.animateTo(
          next,
          duration: kThemeAnimationDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _request(int revision, int offset, {bool refresh = false}) {
    if (!_current(revision) ||
        _loading ||
        _opening != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _loading = true;
      _retryOffset = null;
      _changed = false;
    });
    unawaited(_load(++_revision, offset, refresh: refresh));
  }

  Future<void> _load(int revision, int offset, {required bool refresh}) async {
    final library = widget.library;
    try {
      var ids = _ids;
      var titles = _shareTitles;
      List<Book>? rows;
      if (refresh) {
        final results = await library.queryShelf(
          ShelfView(filters: const {ShelfRule.favorites: true}),
          limit: _pageSize,
        );
        if (!_current(revision)) return;
        ids = results.ids.toSet().toList(growable: false);
        if (offset >= ids.length) {
          offset = ids.isEmpty ? 0 : (ids.length - 1) ~/ _pageSize * _pageSize;
        }
        // Only a new leading snapshot may change the Discord preview.
        final first = results.items;
        if (!_matches(ids.take(_pageSize).toList(), first)) {
          _unavailable();
          return;
        }
        titles = [for (final book in first.take(5)) book.title];
        if (offset == 0) rows = first;
      }
      final requested = ids
          .skip(offset)
          .take(_pageSize)
          .toList(growable: false);
      final books = rows ?? await library.shelfPage(requested);
      if (!_current(revision)) return;
      if (!_matches(requested, books)) {
        _unavailable();
        return;
      }
      setState(() {
        // A refresh after Book Detail creates a new shelf ID list. Keep the
        // strip mounted when the same twelve (or fewer) books remain in order.
        if (offset != _offset || !_matches(requested, _books)) _page = Object();
        _ids = ids;
        _shareTitles = titles;
        _books = books;
        _offset = offset;
        _loading = false;
      });
    } on StaleShelf {
      if (_current(revision)) _unavailable();
    } catch (_) {
      if (_current(revision)) {
        _unavailable(retryOffset: offset, keepPage: !refresh);
      }
    }
  }

  bool _matches(List<int> ids, List<Book> books) {
    if (ids.length != books.length) return false;
    for (var i = 0; i < books.length; i++) {
      if (books[i].id != ids[i] || !books[i].favorite) return false;
    }
    return true;
  }

  void _unavailable({int? retryOffset, bool keepPage = false}) {
    setState(() {
      _loading = false;
      _retryOffset = retryOffset;
      _changed = retryOffset == null;
      // Only a failed page turn can keep the previously loaded page. A
      // changed shelf or a failed refresh needs a fresh leading snapshot.
      if (!keepPage) {
        _ids = const [];
        _books = const [];
        _shareTitles = const [];
      }
    });
  }

  Future<void> _open(LinkedLibrary library, int id, int revision) async {
    final settings = ReadingScope.maybeOf(context);
    if (settings == null ||
        !_current(revision) ||
        _loading ||
        _opening != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => _opening = id);
    var refresh = false;
    try {
      await openBookById(
        context,
        library: library,
        id: id,
        current: () =>
            _current(revision) && ModalRoute.isCurrentOf(context) == true,
        open: (book, current) async {
          if (!book.favorite) {
            refresh = current();
            return;
          }
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  BookPage(book: book, library: library, settings: settings),
            ),
          );
          refresh = current();
        },
      );
    } finally {
      if (_current(revision)) {
        setState(() => _opening = null);
        if (refresh) _request(revision, _offset, refresh: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_privacy == null) return const SizedBox.shrink();
    final s = context.l10n;
    final library = widget.library;
    final canOpen = ReadingScope.maybeOf(context) != null;
    final revision = _revision;
    final ready = !_loading && _opening == null;
    final retry = _retryOffset;
    final pages = (_ids.length + _pageSize - 1) ~/ _pageSize;
    String pageLabel(int offset) =>
        s.setupPosition(offset ~/ _pageSize + 1, pages);
    final labels = MaterialLocalizations.of(context);
    final books = _books;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(s.profileLocalFavorites, icon: Icons.favorite_border),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (widget.repository case final DiscordSharing sharing
                when _shareTitles.isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.share_outlined),
                label: Text(s.discordActivityFavorites),
                onPressed: !ready || retry != null
                    ? null
                    : () async {
                        if (!_current(revision) ||
                            ModalRoute.isCurrentOf(context) != true) {
                          return;
                        }
                        await shareDiscordActivity(
                          context,
                          sharing: sharing,
                          kind: 'favorites',
                          username: widget.username,
                          titles: _shareTitles,
                        );
                      },
              ),
            if (books.isNotEmpty)
              ValueListenableBuilder<({bool before, bool after})>(
                valueListenable: _edges,
                builder: (_, edges, _) => !edges.before && !edges.after
                    ? const SizedBox.shrink()
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: s.libraryCareEarlierFavorites,
                            onPressed: ready && edges.before
                                ? () => _move(-1)
                                : null,
                            icon: const Icon(Icons.chevron_left_rounded),
                          ),
                          IconButton(
                            tooltip: s.libraryCareLaterFavorites,
                            onPressed: ready && edges.after
                                ? () => _move(1)
                                : null,
                            icon: const Icon(Icons.chevron_right_rounded),
                          ),
                        ],
                      ),
              ),
            IconButton(
              tooltip: retry == null
                  ? s.refresh
                  : pages > 1
                  ? s.communityPair(s.retry, pageLabel(retry))
                  : s.retry,
              onPressed: ready
                  ? () => _request(
                      revision,
                      retry ?? _offset,
                      refresh: retry == null || _ids.isEmpty,
                    )
                  : null,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (!ready) LinearProgressIndicator(semanticsLabel: s.loading),
        if (_changed || retry != null)
          Semantics(
            liveRegion: true,
            child: Text(
              _changed
                  ? s.libraryCareFavoritesChanged
                  : retry != null && pages > 1
                  ? s.communityPair(pageLabel(retry), s.shelfLoadFailed)
                  : s.shelfLoadFailed,
            ),
          )
        else if (books.isEmpty && !_loading)
          Text(s.libraryCareNoLocalFavorites),
        if (books.isNotEmpty)
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) => _track(event.metrics),
            child: NotificationListener<ScrollNotification>(
              onNotification: (event) => _track(event.metrics),
              child: SizedBox(
                height: 150 + MediaQuery.textScalerOf(context).scale(44),
                child: ListView.separated(
                  key: ObjectKey(_page),
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  itemCount: books.length,
                  separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                  itemBuilder: (_, index) {
                    final book = books[index];
                    return SizedBox(
                      key: ValueKey(book.id),
                      width: MediaQuery.textScalerOf(context)
                          .scale(100)
                          .clamp(100.0, 172.0)
                          .toDouble(),
                      child: InkWell(
                        onTap: ready && canOpen && library is LinkedLibrary
                            ? () => _open(library, book.id, revision)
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
        if (_ids.length > _pageSize)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                tooltip: labels.previousPageTooltip,
                onPressed: ready && _offset > 0
                    ? () => _request(revision, _offset - _pageSize)
                    : null,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Semantics(liveRegion: true, child: Text(pageLabel(_offset))),
              IconButton(
                tooltip: labels.nextPageTooltip,
                onPressed: ready && _offset + books.length < _ids.length
                    ? () => _request(revision, _offset + _pageSize)
                    : null,
                icon: const Icon(Icons.arrow_forward_rounded),
              ),
            ],
          ),
        const SizedBox(height: Space.lg),
      ],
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
    required this.read,
    required this.enabled,
    required this.current,
    required this.onChanged,
    required this.onInvalid,
    required this.post,
  });
  final CloudProfile profile;
  final _ProfileDiscussion discussion;
  final Future<ProfileSocial> Function() read;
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

  bool get _active =>
      mounted &&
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
    return comments
        .where(
          (comment) =>
              comment.author.toLowerCase().contains(query) ||
              comment.text.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  Future<void> _load() async {
    // User controls already respect widget.enabled. After a completed post
    // the parent may still be waiting for the next frame to re-enable them.
    if (_busy || !_active) return;
    final profile = widget.profile;
    bool current() => _active && identical(profile, widget.profile);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.read();
      if (!current()) return;
      final length = _matches(data.comments ?? const []).length;
      setState(() {
        _view.data = data;
        if (_view.start >= length) {
          _view.start = length == 0 ? 0 : (length - 1) ~/ _window * _window;
        }
      });
      widget.onChanged();
    } catch (error) {
      if (!current()) return;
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
      if (!mounted ||
          !approved ||
          !_active ||
          !widget.enabled ||
          !identical(profile, widget.profile) ||
          _view.draft != text ||
          !identical(security, SecurityScope.maybeOf(context)) ||
          session != security?.coverSession ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      await widget.post(text);
      if (!mounted || !_active || !identical(profile, widget.profile)) return;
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
    if (mounted && _active && ModalRoute.isCurrentOf(context) == true) {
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
    Widget retry(String title, CommunityIssue issue) => Semantics(
      liveRegion: true,
      child: ListTile(
        leading: const Icon(Icons.cloud_off_outlined),
        title: Text(title),
        subtitle: Text(s.communityFailure(issue)),
        trailing: IconButton(
          tooltip: s.retry,
          onPressed: enabled ? _load : null,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ),
    );
    String count(int value) => value >= 1000
        ? s.profileCountLimit(s.formatNumber(value))
        : s.formatNumber(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          children: [
            if (_error case final issue?)
              retry(s.profileMediaSocial, issue)
            else
              ActionTile(
                icon: Icons.forum_outlined,
                title: s.profileMediaSocial,
                subtitle: _busy
                    ? s.loading
                    : data == null
                    ? s.profileMediaSocialRequest
                    : s.refresh,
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
                _RecentActivity(items: items)
              else if (_error == null)
                retry(s.profileMediaRecent, CommunityIssue.unavailable),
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
                        tooltip: MaterialLocalizations.of(context)
                            .previousPageTooltip,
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
                        tooltip: MaterialLocalizations.of(context)
                            .nextPageTooltip,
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
                    title: Text(
                      loaded.isEmpty
                          ? s.profileNoComments
                          : s.libraryCareCommentEmpty,
                    ),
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
                    Text(title, style: theme.textTheme.titleSmall),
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
