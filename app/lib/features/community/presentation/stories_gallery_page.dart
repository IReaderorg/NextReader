import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../community_services.dart';
import 'community_controls.dart';
import 'discord_share.dart';

part 'community_artwork.dart';

Future<void> showCommunityStoriesPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CommunityStoriesPage.new);

Future<void> showCharacterArtGalleryPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CharacterArtGalleryPage.new);

class CommunityStoriesPage extends StatefulWidget {
  const CommunityStoriesPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityStoriesPage> createState() => _CommunityStoriesPageState();
}

class _CommunityStoriesPageState extends State<CommunityStoriesPage> {
  final _searchCtrl = TextEditingController();
  List<CommunityBookItem> _books = const [];
  bool _loading = true;
  CommunityIssue? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final books = await widget.repository.fetchCommunityBooks(
        query: _searchCtrl.text,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _books = books;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = communityIssue(error);
        _loading = false;
      });
    }
  }

  Future<void> _publish() async {
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.communityPublishStory,
      hint: s.communityStoryAudience,
      action: s.communityPublish,
      fields: [
        PromptField('story-title', s.title),
        PromptField('story-author', s.author),
        PromptField(
          'story-genres',
          s.communityGenres,
          initial: s.communityFantasy,
        ),
        PromptField('story-description', s.description, lines: 2),
        PromptField(
          'story-chapter',
          s.communityFirstChapter,
          initial: s.communityChapterOne,
        ),
        PromptField('story-body', s.communityChapterText, lines: 5),
      ],
      submit: (values) async {
        await widget.repository.publishCommunityBook(
          title: values[0],
          author: values[1],
          genres: values[2],
          description: values[3],
          chapterTitle: values[4],
          chapterContent: values[5],
        );
      },
      errorText: communityErrorText,
    );
    if (!mounted || result == null) return;
    notify(context, context.l10n.communityPublishedStory);
    await _load();
  }

  Future<void> _openBook(CommunityBookItem book) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _CommunityBookChaptersPage(
          book: book,
          repository: widget.repository,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.communityStories),
        actions: [
          IconButton(
            tooltip: s.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _publish,
        icon: const Icon(Icons.add_rounded),
        label: Text(s.communityPublish),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                Space.page,
                Space.sm,
                Space.page,
                96,
              ),
              children: [
                TextField(
                  controller: _searchCtrl,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    hintText: s.communitySearchStories,
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: IconButton(
                      tooltip: s.search,
                      icon: const Icon(Icons.arrow_forward_rounded),
                      onPressed: _load,
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(Space.xl),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  CommunityErrorPanel(
                    title: s.communityStoriesFailed,
                    issue: _error!,
                    retry: _load,
                  )
                else if (_books.isEmpty)
                  EmptyPanel(
                    icon: Icons.auto_stories_outlined,
                    title: s.communityNoStories,
                    message: s.communityNoStoriesHint,
                  )
                else
                  for (final book in _books) ...[
                    Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: Space.card,
                      child: InkWell(
                        borderRadius: Space.card,
                        onTap: () => _openBook(book),
                        child: Padding(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      book.title,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                  Flexible(
                                    child: Chip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(
                                        book.status,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                s.communityStoryInfo(
                                  book.author.isEmpty
                                      ? s.communityUnknownAuthor
                                      : book.author,
                                  s.appHomeChapters(book.chapterCount),
                                  s.communityViews(book.viewCount),
                                ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              if (book.description.isNotEmpty) ...[
                                const SizedBox(height: Space.sm),
                                Text(
                                  book.description,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              if (book.genres.isNotEmpty) ...[
                                const SizedBox(height: Space.sm),
                                Wrap(
                                  spacing: Space.xs,
                                  runSpacing: Space.xs,
                                  children: [
                                    for (final g in book.genres.take(4))
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(g),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: Space.md),
                  ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CommunityBookChaptersPage extends StatefulWidget {
  const _CommunityBookChaptersPage({
    required this.book,
    required this.repository,
  });

  final CommunityBookItem book;
  final CommunityRepository repository;

  @override
  State<_CommunityBookChaptersPage> createState() =>
      _CommunityBookChaptersPageState();
}

class _CommunityBookChaptersPageState
    extends State<_CommunityBookChaptersPage> {
  List<CommunityChapterItem> _chapters = const [];
  bool _loading = true;
  CommunityIssue? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await widget.repository.fetchCommunityChapters(
        widget.book.id,
      );
      if (!mounted) return;
      setState(() {
        _chapters = rows;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = communityIssue(err);
        _loading = false;
      });
    }
  }

  Future<void> _openChapter(CommunityChapterItem chapter) async {
    try {
      final content = await widget.repository.fetchCommunityChapterContent(
        chapter.id,
      );
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => Scaffold(
            appBar: AppBar(title: Text(chapter.name)),
            body: SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Space.page),
                    child: SelectableText(
                      content,
                      style: Theme.of(context).textTheme.bodyLarge
                          ?.copyWith(fontFamily: 'Lora', height: 1.7),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.book.title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? SingleChildScrollView(
              child: CommunityErrorPanel(
                title: context.l10n.syncConfigChapterLoad,
                issue: _error!,
                retry: _load,
              ),
            )
          : _chapters.isEmpty
          ? EmptyPanel(
              title: context.l10n.communityNoChapters,
              message: context.l10n.communityNoChaptersHint,
            )
          : ListView.builder(
              itemCount: _chapters.length,
              itemBuilder: (context, i) {
                final ch = _chapters[i];
                final s = context.l10n;
                final language = ch.translatorName.isEmpty
                    ? ch.language
                    : s.communityPair(ch.language, ch.translatorName);
                return ListTile(
                  title: Text(ch.name),
                  subtitle: Text(
                    ch.ratingCount > 0
                        ? s.communityRating(
                            language,
                            ch.rating.toStringAsFixed(1),
                          )
                        : language,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _openChapter(ch),
                );
              },
            ),
    );
  }
}

class CharacterArtGalleryPage extends StatefulWidget {
  const CharacterArtGalleryPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CharacterArtGalleryPage> createState() =>
      _CharacterArtGalleryPageState();
}

class _CharacterArtGalleryPageState extends State<CharacterArtGalleryPage> {
  List<CharacterArtItem> _items = const [];
  final _recent = <ArtworkReceipt>[];

  Future<void> _compose(DiscordSharing sharing) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => DiscordArtPage(
        sharing: sharing,
        onPosted: (receipt) {
          if (!mounted) return;
          setState(() {
            _recent.insert(0, receipt);
            if (_recent.length > 50) _recent.removeLast();
          });
        },
      ),
    ),
  );

  Future<void> _showRecent() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => ListView.builder(
        padding: Space.sheet,
        itemCount: _recent.length + 1,
        itemBuilder: (_, i) {
          if (i == 0) return Text(context.l10n.artModelsRecentHint);
          final receipt = _recent[i - 1];
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(receipt.character),
            subtitle: Text([
              receipt.title, receipt.author, receipt.model, receipt.description,
            ].where((v) => v.isNotEmpty).join(' · ')),
            trailing: IconButton(
              tooltip: context.l10n.artModelsForget,
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: () {
                setState(() => _recent.removeAt(i - 1));
                if (_recent.isEmpty) {
                  Navigator.pop(context);
                } else {
                  update(() {});
                }
              },
            ),
          );
        },
      ),
    ),
  );
  bool _loading = true;
  CommunityIssue? _error;
  bool _liking = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await widget.repository.fetchApprovedCharacterArt();
      if (!mounted || request != _request) return;
      setState(() {
        _items = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = communityIssue(error);
        _loading = false;
      });
    }
  }

  Future<void> _uploadArt() async {
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.communitySubmitArtTitle,
      hint: s.communityArtAudience,
      action: s.communitySubmit,
      fields: [
        PromptField('art-character', s.communityCharacterName),
        PromptField('art-novel', s.bookTitle),
        PromptField(
          'art-image-url',
          s.communityImageUrl,
          keyboardType: TextInputType.url,
        ),
        PromptField('art-model', s.communityModel),
        PromptField('art-description', s.description, lines: 2),
      ],
      submit: (values) async {
        await widget.repository.submitCharacterArt(
          characterName: values[0],
          bookTitle: values[1],
          imageUrl: values[2],
          aiModel: values[3],
          description: values[4],
        );
      },
      errorText: communityErrorText,
    );
    if (!mounted || result == null) return;
    notify(context, context.l10n.communityArtSubmitted);
    await _load();
  }

  Future<void> _toggleLike(String artId) async {
    if (_liking) return;
    setState(() => _liking = true);
    try {
      await widget.repository.toggleCharacterArtLike(artId);
      if (mounted) await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _liking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.characterArtGallery),
        actions: [
          if (_recent.isNotEmpty)
            IconButton(
              tooltip: l10n.artModelsRecent,
              icon: const Icon(Icons.history),
              onPressed: _showRecent,
            ),
          if (widget.repository is DiscordSharing)
            IconButton(
              tooltip: l10n.artModelsByLink,
              icon: const Icon(Icons.add_link),
              onPressed: _uploadArt,
            ),
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          if (widget.repository case final DiscordSharing sharing) {
            _compose(sharing);
          } else {
            _uploadArt();
          }
        },
        icon: const Icon(Icons.upload_rounded),
        label: Text(widget.repository is DiscordSharing ? l10n.artModelsUpload : l10n.communitySubmitArt),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? SingleChildScrollView(
                    child: CommunityErrorPanel(
                      title: l10n.communityGalleryFailed,
                      issue: _error!,
                      retry: _load,
                    ),
                  )
                : _items.isEmpty
                ? EmptyPanel(
                    icon: Icons.palette_outlined,
                    title: l10n.communityNoArt,
                    message: l10n.communityNoArtHint,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                      Space.page,
                      Space.sm,
                      Space.page,
                      96,
                    ),
                    itemCount: _items.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: Space.md),
                    itemBuilder: (context, index) {
                      final art = _items[index];
                      final artist = art.submitterUsername.isEmpty
                          ? l10n.community
                          : art.submitterUsername;
                      return Material(
                        key: ValueKey(art.id),

                        color: colors.surfaceContainerLow,
                        borderRadius: Space.card,
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (art.imageUrl.isNotEmpty ||
                                art.thumbnailUrl.isNotEmpty)
                              SizedBox(
                                height: 220,
                                child: _CommunityArtwork(
                                  art: art,
                                  repository: widget.repository,
                                ),
                              ),

                            Padding(
                              padding: const EdgeInsets.all(Space.md),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    art.characterName,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    art.bookTitle,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (art.description.isNotEmpty) ...[
                                    const SizedBox(height: Space.xs),
                                    Text(art.description),
                                  ],
                                  const SizedBox(height: Space.xs),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          art.aiModel.isEmpty
                                              ? l10n.communityByArtist(artist)
                                              : l10n.communityByModel(
                                                  artist,
                                                  art.aiModel,
                                                ),

                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      ),
                                      Tooltip(
                                        message: art.likedByMe
                                            ? l10n.communityUnlike
                                            : l10n.communityLike,
                                        child: TextButton.icon(
                                          onPressed: _liking
                                              ? null
                                              : () => _toggleLike(art.id),
                                          icon: Icon(
                                            art.likedByMe
                                                ? Icons.favorite_rounded
                                                : Icons.favorite_border_rounded,
                                            size: 18,
                                          ),
                                          label: Text(
                                            l10n.formatNumber(art.likesCount),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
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
