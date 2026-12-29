part of 'stories_gallery_page.dart';

/// The Discord relay can send artwork but cannot enumerate channel messages.
/// Keep the approved Supabase collection on its own, explicitly opened route.
class CharacterArtGalleryPage extends StatefulWidget {
  const CharacterArtGalleryPage({
    super.key,
    required this.repository,
    this.bookTitle = '',
    this.bookAuthor = '',
  });

  final CommunityRepository repository;
  final String bookTitle;
  final String bookAuthor;

  @override
  State<CharacterArtGalleryPage> createState() =>
      _CharacterArtGalleryPageState();
}

class _CharacterArtGalleryPageState extends State<CharacterArtGalleryPage> {
  final _filter = TextEditingController();
  SecurityController? _owner;
  Object? _reading;
  int? _session;
  int _scope = 0;
  bool _bookApproved = false;
  ModalRoute<dynamic>? _approval;

  void _reset() {
    _scope++;
    _bookApproved = false;
    _filter.clear();
    final dialog = _approval;
    _approval = null;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (!identical(owner, _owner) ||
        !identical(reading, _reading) ||
        owner?.coverSession != _session ||
        owner?.sealed == true ||
        reading?.incognito == true) {
      _reset();
    }
    _owner = owner;
    _reading = reading;
    _session = owner?.coverSession;
  }

  @override
  void didUpdateWidget(CharacterArtGalleryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository) ||
        oldWidget.bookTitle != widget.bookTitle ||
        oldWidget.bookAuthor != widget.bookAuthor) {
      _reset();
    }
  }

  @override
  void dispose() {
    _reset();
    _filter.dispose();
    super.dispose();
  }

  Future<void> _compose(DiscordSharing sharing) async {
    final owner = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (owner?.sealed == true ||
        reading?.incognito == true ||
        ModalRoute.of(context)?.isCurrent != true ||
        !identical(sharing, widget.repository)) {
      return;
    }
    final title = widget.bookTitle;
    final author = widget.bookAuthor;
    bool attached() =>
        mounted &&
        identical(widget.repository, sharing) &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        owner?.sealed != true &&
        reading?.incognito != true &&
        widget.bookTitle == title &&
        widget.bookAuthor == author;
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DiscordArtPage(
          sharing: sharing,
          bookTitle: title,
          bookAuthor: author,
          currentDraft: attached,
          onPosted: (receipt) {
            if (!attached()) return;
            // The picker can obscure the app before the composer obtains
            // final approval. Record the receipt in that approved session.
            final recent = sharing.recentArtwork(owner?.coverSession);
            setState(() {
              recent.insert(0, receipt);
              if (recent.length > 50) recent.removeLast();
            });
          },
        ),
      ),
    );
  }

  Future<void> _approved({bool book = false}) async {
    if (_approval?.isActive == true ||
        ModalRoute.isCurrentOf(context) != true ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true) {
      return;
    }
    final repository = widget.repository;
    final title = book ? widget.bookTitle : '';
    final scope = _scope;
    FocusScope.of(context).unfocus();
    if (book) {
      final owner = SecurityScope.maybeOf(context);
      final reading = ReadingScope.maybeOf(context);
      final route = ModalRoute.of(context);
      final session = owner?.coverSession;
      bool allowed() =>
          mounted &&
          scope == _scope &&
          identical(repository, widget.repository) &&
          identical(owner, SecurityScope.maybeOf(context)) &&
          identical(reading, ReadingScope.maybeOf(context)) &&
          session == owner?.coverSession &&
          owner?.sealed != true &&
          reading?.incognito != true &&
          route?.isCurrent == true &&
          widget.bookTitle == title;
      if (!allowed() ||
          title.isEmpty ||
          widget.repository is! CharacterArtDetails) {
        return;
      }
      if (!_bookApproved) {
        final s = context.l10n;
        final confirmed = await confirmReaderAction(
          context,
          s.artGalleryTitleSearch,
          s.artGalleryTitleConsent(title),
          action: s.search,
          onRoute: (route) => _approval = route,
        );
        if (scope == _scope) _approval = null;
        if (!confirmed || !mounted || !allowed()) return;
        _bookApproved = true;
      }
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            _ApprovedArtworkPage(repository: repository, bookTitle: title),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repository = widget.repository;
    if (repository is! DiscordSharing) {
      return _ApprovedArtworkPage(repository: repository);
    }
    final sharing = repository as DiscordSharing;
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final security = SecurityScope.maybeOf(context);
    final private =
        security?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    final receipts = private
        ? const <ArtworkReceipt>[]
        : sharing.recentArtwork(security?.coverSession);
    final query = _filter.text.trim().toLowerCase();
    final scope = _scope;
    final recent = [
      for (final (index, post) in receipts.indexed)
        if (query.isEmpty ||
            post.character.toLowerCase().contains(query) ||
            post.title.toLowerCase().contains(query) ||
            post.author.toLowerCase().contains(query) ||
            post.model.toLowerCase().contains(query) ||
            post.description.toLowerCase().contains(query))
          (index, post),
    ];
    final hasBook =
        widget.bookTitle.isNotEmpty && repository is CharacterArtDetails;
    return Scaffold(
      appBar: AppBar(title: Text(s.characterArtGallery)),
      floatingActionButton: private
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _compose(sharing),
              icon: const Icon(Icons.add),
              label: Text(s.artModelsUpload),
            ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView.builder(
              key: ValueKey(scope),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.md,
                Space.md,
                112,
              ),
              itemCount: private ? 1 : 1 + recent.length,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Card(
                        margin: EdgeInsets.zero,
                        color: colors.primaryContainer,
                        child: Padding(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.palette_outlined,
                                    size: 32,
                                    color: colors.onPrimaryContainer,
                                  ),
                                  const SizedBox(width: Space.md),
                                  Expanded(
                                    child: Text(
                                      s.artGalleryDiscord,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            color: colors.onPrimaryContainer,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: Space.md),
                              Text(
                                s.artGalleryDescription,
                                style: TextStyle(
                                  color: colors.onPrimaryContainer,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: () => showProjectLink(
                                  context,
                                  ProjectLink.discord,
                                ),
                                icon: const Icon(Icons.open_in_new),
                                label: Text(s.artGalleryOpen),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.md),
                      if (hasBook && !private)
                        ListTile(
                          leading: const Icon(Icons.image_search),
                          title: Text(s.artGalleryTitleSearch),
                          subtitle: Text(
                            widget.bookTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _approved(book: true),
                        ),
                      ListTile(
                        leading: const Icon(Icons.collections_outlined),
                        title: Text(s.artGalleryApproved),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: private ? null : () => _approved(),
                      ),
                      const SizedBox(height: Space.md),
                      Text(
                        s.artModelsRecent,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: Space.sm),
                      if (private || receipts.isEmpty)
                        Card(
                          margin: EdgeInsets.zero,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Text(
                              private ? s.discordRestricted : s.artGalleryEmpty,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      else ...[
                        Text(
                          s.artGallerySession,
                          style: theme.textTheme.bodySmall,
                        ),
                        if (receipts.length > 1 || _filter.text.isNotEmpty) ...[
                          const SizedBox(height: Space.md),
                          TextField(
                            controller: _filter,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: s.libraryCareSearchReceipts,
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: _filter.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: s.clearSearch,
                                      icon: const Icon(Icons.close_rounded),
                                      onPressed: () => setState(_filter.clear),
                                    ),
                            ),
                          ),
                          if (query.isNotEmpty)
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                recent.isEmpty
                                    ? s.noResultsFound
                                    : s.settingsResultCount(recent.length),
                              ),
                            ),
                        ],
                      ],
                    ],
                  );
                }
                final (source, receipt) = recent[index - 1];
                return ListTile(
                  leading: const Icon(Icons.image_outlined),
                  title: Text(receipt.character),
                  subtitle: Text(
                    [
                      receipt.title,
                      receipt.author,
                      receipt.model,
                      receipt.description,
                    ].where((part) => part.isNotEmpty).join(' · '),
                  ),
                  trailing: IconButton(
                    tooltip: s.artModelsForget,
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () {
                      if (!mounted ||
                          scope != _scope ||
                          ModalRoute.isCurrentOf(context) != true ||
                          !identical(sharing, widget.repository) ||
                          security?.sealed == true ||
                          security?.coverSession != _session ||
                          ReadingScope.maybeOf(context)?.incognito == true ||
                          !identical(
                            receipts,
                            sharing.recentArtwork(_session),
                          ) ||
                          source >= receipts.length ||
                          receipts[source] != receipt) {
                        return;
                      }
                      setState(() {
                        receipts.removeAt(source);
                        if (receipts.isEmpty) _filter.clear();
                      });
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
