part of 'leaderboard_profile_page.dart';

class _ProfileAvatar extends StatefulWidget {
  const _ProfileAvatar({
    super.key,
    required this.profile,
    required this.repository,
  });
  final CloudProfile profile;
  final CommunityRepository repository;

  @override
  State<_ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<_ProfileAvatar> {
  Uint8List? _image;
  bool _loading = false;

  Future<void> _load(ProfileActivity activity, String host) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.profileLoadAvatar,
      s.profileAvatarNotice(host),
      action: s.profileLoadAvatar,
    );
    if (!mounted || !approved || _loading ||
        SecurityScope.maybeOf(context)?.sealed == true) return;
    setState(() => _loading = true);
    try {
      final bytes = await activity.avatar(
        widget.profile.id,
        widget.profile.avatarUrl,
        approved: approved,
      );
      if (mounted) setState(() => _image = bytes);
    } catch (error) {
      if (mounted) notify(context, s.communityFailure(communityIssue(error)));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final host = Uri.tryParse(widget.profile.avatarUrl)?.host ?? '';
    final colors = Theme.of(context).colorScheme;
    final fallback = Text(
      s.accountName(widget.profile).characters.first.toUpperCase(),
      style: Theme.of(context).textTheme.displaySmall?.copyWith(
        color: colors.onPrimary,
        fontWeight: FontWeight.bold,
      ),
    );
    if (_image case final bytes?) {
      return ClipOval(
        child: Image.memory(
          bytes,
          width: 56,
          height: 56,
          fit: BoxFit.cover,
          semanticLabel: s.accountName(widget.profile),
          errorBuilder: (_, _, _) => CircleAvatar(radius: 28, child: fallback),
        ),
      );
    }
    return CircleAvatar(
      radius: 28,
      backgroundColor: colors.primary,
      foregroundColor: colors.onPrimary,
      child: switch (widget.repository) {
        ProfileActivity activity when host.isNotEmpty => IconButton(
          tooltip: s.profileLoadAvatar,
          color: colors.onPrimary,
          onPressed: _loading ? null : () => _load(activity, host),
          icon: _loading
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator())
              : const Icon(Icons.account_circle_outlined, size: 32),
        ),
        _ => fallback,
      },
    );
  }
}

class _ProfileFavorites extends StatefulWidget {
  const _ProfileFavorites({
    super.key, required this.library, required this.username, required this.repository,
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
            builder: (_) => BookPage(book: book, library: library, settings: settings),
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
                    context, sharing: sharing, kind: 'favorites', username: widget.username,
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
                          Expanded(child: Center(child: BookCover(book: book, library: library, width: 88))),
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
  bool _busy = false;
  CommunityIssue? _error;
  ProfileSocial? _data;

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.activity.social(widget.profileId);
      if (!mounted) return;
      setState(() => _data = data);
      widget.onChanged(data);
    } catch (error) {
      if (mounted) {
        widget.onChanged(null);
        setState(() {
          _data = null;
          _error = communityIssue(error);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _comment() async {
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.profileComment,
      hint: s.profileCommentAudience,
      action: s.profilePost,
      fields: [PromptField('profile-comment', s.profileComment, lines: 4)],
      submit: (values) => widget.activity.postComment(
        widget.profileId,
        values.single,
        approved: true,
      ),
      errorText: communityErrorText,
    );
    if (mounted && result != null) {
      notify(context, s.profilePosted);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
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
              title: s.profileSocial,
              subtitle: _error == null
                  ? _busy ? s.loading : data == null ? s.profileLoadSocial : s.refresh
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
              if (data.comments case final comments?) ...[
                for (final comment in comments)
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
                    trailing: comment.likes == 0 ? null : Chip(
                      avatar: const Icon(Icons.favorite_outline, size: 16),
                      label: Text(s.formatNumber(comment.likes)),
                    ),
                  ),
                if (comments.isEmpty) ListTile(title: Text(s.profileNoComments)),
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
