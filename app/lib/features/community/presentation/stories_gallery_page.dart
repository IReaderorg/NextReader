import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/motion.dart' show LoadingSpinner;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../community_services.dart';
import '../project_links.dart';
import 'art_detail.dart';
import 'community_controls.dart';
import 'discord_share.dart';

part 'community_artwork.dart';
part 'discord_gallery.dart';

Future<void> showCommunityStoriesPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CommunityStoriesPage.new);

Future<void> showCharacterArtGalleryPage(
  BuildContext context, {
  CommunityRepository? repository,
  String bookTitle = '',
  String bookAuthor = '',
}) => openCommunityPage(
  context,
  repository,
  ({required repository}) => CharacterArtGalleryPage(
    repository: repository,
    bookTitle: bookTitle,
    bookAuthor: bookAuthor,
  ),
);

class CommunityStoriesPage extends StatefulWidget {
  const CommunityStoriesPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityStoriesPage> createState() => _CommunityStoriesPageState();
}

class _CommunityStoriesPageState extends State<CommunityStoriesPage>
    with CommunitySubmissionPrompt<CommunityStoriesPage> {
  final _searchCtrl = TextEditingController();
  String? _pendingQuery;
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

  Future<void> _load({bool afterPublication = false}) async {
    final query = _searchCtrl.text;
    if (!afterPublication && _loading && _pendingQuery == query) return;
    _pendingQuery = query;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final books = await widget.repository.fetchCommunityBooks(query: query);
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
    final repository = widget.repository;
    final request = _request;
    final s = context.l10n;
    final result = await reviewCommunitySubmission(
      repository: repository,
      kind: 'story',
      current: () =>
          request == _request && identical(repository, widget.repository),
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
      submit: (values, approval) async {
        await repository.publishCommunityBook(
          approval: approval,
          title: values[0],
          author: values[1],
          genres: values[2],
          description: values[3],
          chapterTitle: values[4],
          chapterContent: values[5],
        );
      },
    );
    if (!mounted || result == null) return;
    notify(context, context.l10n.communityPublishedStory);
    await _load(afterPublication: true);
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
  bool _loading = false;
  CommunityChapterItem? _opening;
  CommunityIssue? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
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
    if (_opening != null || ModalRoute.isCurrentOf(context) != true) return;
    final repository = widget.repository;
    final bookId = widget.book.id;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    if (owner?.sealed == true) return;
    setState(() => _opening = chapter);
    try {
      final content = await repository.fetchCommunityChapterContent(chapter.id);
      if (!mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          !identical(repository, widget.repository) ||
          widget.book.id != bookId ||
          !identical(owner, SecurityScope.maybeOf(context)) ||
          owner?.sealed == true ||
          session != owner?.coverSession) {
        return;
      }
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
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _opening = null);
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
                  trailing: identical(ch, _opening)
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right_rounded),
                  onTap: _opening == null ? () => _openChapter(ch) : null,
                );
              },
            ),
    );
  }
}

class _ApprovedArtworkPage extends StatefulWidget {
  const _ApprovedArtworkPage({required this.repository, this.bookTitle = ''});

  final CommunityRepository repository;
  final String bookTitle;

  @override
  State<_ApprovedArtworkPage> createState() => _ApprovedArtworkPageState();
}

// A card can keep the compressed thumbnail while its caption is still on
// screen. Only a visible card or the open detail needs the decoded frame.
class _GalleryThumbnail {
  late final Future<Uint8List?> task;
  int holders = 0;
  int viewers = 0;
  bool pending = true;
  bool failed = false;
  bool retired = false;

  void hide() {
    if (viewers > 0) viewers--;
  }

  void evict() {
    if (pending) return;
    unawaited(
      task.then<void>((bytes) async {
        if (bytes != null && bytes.isNotEmpty && (retired || viewers == 0)) {
          await MemoryImage(bytes).evict();
        }
      }),
    );
  }
}

class _ApprovedArtworkPageState extends State<_ApprovedArtworkPage>
    with
        WidgetsBindingObserver,
        CommunitySubmissionPrompt<_ApprovedArtworkPage> {
  List<CharacterArtItem> _items = const [];
  bool _loading = false;
  CommunityIssue? _error;
  bool _liking = false;
  int _request = 0;
  bool _restricted = false;
  bool _expired = false;
  int _scope = 0;
  bool _started = false;
  SecurityController? _owner;
  int? _session;
  int? _artRevision;
  static const _maxRetainedThumbnails = 64;
  final _thumbnails = <(String, String, String), _GalleryThumbnail>{};

  (String, String, String) _key(CharacterArtItem art) =>
      (art.id, art.thumbnailUrl, art.imageUrl);

  _GalleryThumbnail? _thumbnail(CharacterArtItem art) {
    if (_restricted ||
        _owner?.hideArtwork == true ||
        _owner?.coverSession != _session ||
        _owner?.artRevision != _artRevision ||
        art.status != ModerationStatus.approved ||
        art.id.isEmpty) {
      return null;
    }
    final key = _key(art);
    final existing = _thumbnails.remove(key);
    if (existing != null && !existing.failed) {
      existing.holders++;
      _thumbnails[key] = existing;
      return existing;
    }
    final entry = _GalleryThumbnail()..holders = 1;
    _thumbnails[key] = entry;
    _pruneThumbnails();
    entry.task = _readThumbnail(art, entry);
    return entry;
  }

  void _pruneThumbnails() {
    if (_thumbnails.length <= _maxRetainedThumbnails) return;
    final evictable = [
      for (final item in _thumbnails.entries)
        if (item.value.holders == 0 && !item.value.pending) item.key,
    ];
    for (final key in evictable) {
      if (_thumbnails.length <= _maxRetainedThumbnails) break;
      final removed = _thumbnails.remove(key);
      if (removed != null) {
        removed.retired = true;
        removed.evict();
      }
    }
  }

  void _forget(CharacterArtItem art, _GalleryThumbnail entry) {
    final key = _key(art);
    if (identical(_thumbnails[key], entry)) _thumbnails.remove(key);
  }

  Future<Uint8List?> _readThumbnail(
    CharacterArtItem art,
    _GalleryThumbnail entry,
  ) async {
    try {
      final bytes = await widget.repository.artwork(art.id);
      if (entry.retired) return null;
      if (bytes.isEmpty) {
        entry.failed = true;
        _forget(art, entry);
        return null;
      }
      return bytes;
    } catch (_) {
      entry.failed = true;
      _forget(art, entry);
      return null;
    } finally {
      entry.pending = false;
      _pruneThumbnails();
    }
  }

  void _release(CharacterArtItem art, _GalleryThumbnail entry) {
    if (entry.holders > 0) entry.holders--;
    if (entry.failed && !entry.pending) {
      _forget(art, entry);
    } else {
      _pruneThumbnails();
    }
  }

  void _clearThumbnails() {
    for (final entry in _thumbnails.values) {
      entry.retired = true;
      entry.evict();
    }
    _thumbnails.clear();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _clearThumbnails();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clearThumbnails();
    super.dispose();
  }

  void _resetGallery() {
    _scope++;
    _request++;
    _loading = false;
    _liking = false;
    _items = const [];
    _error = null;
    _clearThumbnails();
  }

  @override
  void didUpdateWidget(_ApprovedArtworkPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.repository, oldWidget.repository) &&
        widget.bookTitle == oldWidget.bookTitle) {
      return;
    }
    _resetGallery();
    if (widget.bookTitle.isNotEmpty) {
      _expired = true;
      _restricted = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final restricted =
        owner?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    if (_started &&
        (!identical(owner, _owner) ||
            owner?.coverSession != _session ||
            restricted != _restricted)) {
      if (widget.bookTitle.isNotEmpty) _expired = true;
      _resetGallery();
    }
    if (owner?.artRevision != _artRevision) _clearThumbnails();
    _owner = owner;
    _session = owner?.coverSession;
    _artRevision = owner?.artRevision;
    _restricted = restricted || _expired;
    if (!_started) {
      _started = true;
      if (!restricted) _load();
    }
  }

  Future<void> _load() async {
    if (_loading || _restricted || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repository = widget.repository;
      final rows =
          widget.bookTitle.isNotEmpty && repository is CharacterArtDetails
          ? await (repository as CharacterArtDetails).artForBook(
              widget.bookTitle,
              approved: true,
            )
          : await repository.fetchApprovedCharacterArt();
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
    if (_restricted || ModalRoute.isCurrentOf(context) != true) return;
    final scope = _scope;
    final request = _request;
    final repository = widget.repository;
    final s = context.l10n;
    final result = await reviewCommunitySubmission(
      repository: repository,
      kind: 'art',
      current: () =>
          !_restricted &&
          scope == _scope &&
          request == _request &&
          identical(repository, widget.repository),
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
      submit: (values, approval) async {
        await repository.submitCharacterArt(
          approval: approval,
          characterName: values[0],
          bookTitle: values[1],
          imageUrl: values[2],
          aiModel: values[3],
          description: values[4],
        );
      },
    );
    if (!mounted || result == null || scope != _scope || _restricted) return;
    notify(context, context.l10n.communityArtSubmitted);
  }

  Future<void> _details(CharacterArtItem art) async {
    if (_liking || _restricted || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final request = _request;
    final thumbnail = _thumbnails[_key(art)];
    if (thumbnail != null) {
      thumbnail.holders++;
      thumbnail.viewers++;
    }
    final bool changed;
    try {
      changed = await showArtDetail(
        context,
        repository: widget.repository,
        art: art,
        thumbnail: thumbnail?.task,
      );
    } finally {
      if (thumbnail != null) {
        thumbnail.hide();
        _release(art, thumbnail);
      }
    }
    if (changed && mounted && request == _request) await _load();
  }

  Future<void> _toggleLike(String artId) async {
    if (_liking ||
        _loading ||
        _restricted ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final request = _request;
    final scope = _scope;
    setState(() => _liking = true);
    try {
      await widget.repository.toggleCharacterArtLike(artId);
      if (mounted && request == _request) await _load();
    } on CommunityBackendException catch (err) {
      if (mounted &&
          _scope == scope &&
          ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted && _scope == scope) setState(() => _liking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    if (_restricted) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.artGalleryApproved)),
        body: Center(child: Text(l10n.discordRestricted)),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.bookTitle.isEmpty ? l10n.artGalleryApproved : widget.bookTitle,
        ),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            icon: _loading && _items.isNotEmpty
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            onPressed: _loading || _liking ? null : _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _uploadArt,
        icon: const Icon(Icons.add_link),
        label: Text(l10n.communitySubmitArt),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: _loading && _items.isEmpty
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
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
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
                            if (_owner?.hideArtwork != true &&
                                (art.imageUrl.isNotEmpty ||
                                    art.thumbnailUrl.isNotEmpty))
                              SizedBox(
                                height: 220,
                                child: Semantics(
                                  button: true,
                                  label: l10n.artGalleryDetail,
                                  child: InkWell(
                                    onTap: _liking || _loading
                                        ? null
                                        : () => _details(art),
                                    child: _CommunityArtwork(
                                      key: ValueKey((
                                        _scope,
                                        _session,
                                        _artRevision,
                                        art.id,
                                        art.status,
                                      )),
                                      art: art,
                                      load: _thumbnail,
                                      release: _release,
                                    ),
                                  ),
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
                                      IconButton(
                                        tooltip: l10n.artGalleryDetail,
                                        onPressed: _liking || _loading
                                            ? null
                                            : () => _details(art),
                                        icon: const Icon(Icons.open_in_full),
                                      ),
                                      Tooltip(
                                        message: art.likedByMe
                                            ? l10n.communityUnlike
                                            : l10n.communityLike,
                                        child: TextButton.icon(
                                          onPressed: _liking || _loading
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
