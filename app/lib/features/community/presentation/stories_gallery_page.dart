import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';

Future<void> showCommunityStoriesPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        CommunityStoriesPage(repository: repository ?? communityRepository),
  ),
);

Future<void> showCharacterArtGalleryPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        CharacterArtGalleryPage(repository: repository ?? communityRepository),
  ),
);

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
  String? _error;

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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final books = await widget.repository.fetchCommunityBooks(
        query: _searchCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _books = books;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'syncConfig.community';
        _loading = false;
      });
    }
  }

  Future<void> _publish() async {
    final titleCtrl = TextEditingController();
    final authorCtrl = TextEditingController();
    final genresCtrl = TextEditingController(text: 'Fantasy');
    final descCtrl = TextEditingController();
    final chapTitleCtrl = TextEditingController(text: 'Chapter 1');
    final chapBodyCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Publish Community Book'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('story-title'),
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: authorCtrl,
                decoration: const InputDecoration(labelText: 'Author'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: genresCtrl,
                decoration: const InputDecoration(
                  labelText: 'Genres (comma-separated)',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: descCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Description'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: chapTitleCtrl,
                decoration: const InputDecoration(labelText: 'First chapter'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('story-body'),
                controller: chapBodyCtrl,
                maxLines: 5,
                decoration: const InputDecoration(labelText: 'Chapter text'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Publish'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final genres = [
        for (final g in genresCtrl.text.split(','))
          if (g.trim().isNotEmpty) g.trim(),
      ];
      await widget.repository.publishCommunityBook(
        title: titleCtrl.text,
        author: authorCtrl.text,
        description: descCtrl.text,
        genres: genres,
        chapterTitle: chapTitleCtrl.text,
        chapterContent: chapBodyCtrl.text,
      );
      if (!mounted) return;
      notify(context, 'Published to Supabase community_books.');
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      titleCtrl.dispose();
      authorCtrl.dispose();
      genresCtrl.dispose();
      descCtrl.dispose();
      chapTitleCtrl.dispose();
      chapBodyCtrl.dispose();
    }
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('Community Stories'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _publish,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Publish'),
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
                    hintText: 'Search community_books by title or author…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: IconButton(
                      tooltip: 'Search',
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
                  Column(
                    children: [
                      EmptyPanel(
                        icon: Icons.cloud_off_rounded,
                        title: 'Could not load community stories',
                        message: context.l10n.syncCommunityFailure(_error!),
                      ),
                      const SizedBox(height: Space.md),
                      Wrap(
                        spacing: Space.sm,
                        children: [
                          FilledButton.tonal(
                            onPressed: _load,
                            child: const Text('Retry'),
                          ),
                          OutlinedButton(
                            onPressed: () async {
                              await showSyncAndBackupConfig(context);
                              if (mounted) await _load();
                            },
                            child: const Text('Configure Supabase'),
                          ),
                        ],
                      ),
                    ],
                  )
                else if (_books.isEmpty)
                  const EmptyPanel(
                    icon: Icons.auto_stories_outlined,
                    title: 'No community stories found',
                    message: 'Your Supabase community_books table currently has no matching entries.',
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
                                  Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(book.status),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${book.author.isEmpty ? 'Unknown author' : book.author} · ${book.chapterCount} chapters · ${book.viewCount} views',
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
  String? _error;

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
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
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
        notify(context, context.l10n.syncCommunityFailure(err.message));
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
          ? EmptyPanel(
              title: context.l10n.syncConfigChapterLoad,
              message: context.l10n.syncCommunityFailure(_error!),
            )
          : _chapters.isEmpty
          ? const EmptyPanel(
              title: 'No chapters yet',
              message:
                  'No translated chapters have been submitted for this book.',
            )
          : ListView.builder(
              itemCount: _chapters.length,
              itemBuilder: (context, i) {
                final ch = _chapters[i];
                return ListTile(
                  title: Text(ch.name),
                  subtitle: Text(
                    '${ch.language}'
                    '${ch.translatorName.isNotEmpty ? ' · ${ch.translatorName}' : ''}'
                    '${ch.ratingCount > 0 ? ' · ★ ${ch.rating.toStringAsFixed(1)}' : ''}',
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
  bool _loading = true;
  String? _error;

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
      final rows = await widget.repository.fetchApprovedCharacterArt();
      if (!mounted) return;
      setState(() {
        _items = rows;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'syncConfig.community';
        _loading = false;
      });
    }
  }

  Future<void> _uploadArt() async {
    final characterCtrl = TextEditingController();
    final bookCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final modelCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Submit Character Art'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('art-character'),
                controller: characterCtrl,
                decoration: const InputDecoration(labelText: 'Character name'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('art-novel'),
                controller: bookCtrl,
                decoration: const InputDecoration(labelText: 'Book title'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('art-image-url'),
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: 'HTTPS image URL (required)',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: modelCtrl,
                decoration: const InputDecoration(
                  labelText: 'AI model / artist tool (optional)',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: descCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Description'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Submit'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await widget.repository.submitCharacterArt(
        characterName: characterCtrl.text,
        bookTitle: bookCtrl.text,
        imageUrl: urlCtrl.text,
        description: descCtrl.text,
        aiModel: modelCtrl.text,
      );
      if (!mounted) return;
      notify(context, 'Character art submitted to Supabase (pending review).');
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      characterCtrl.dispose();
      bookCtrl.dispose();
      urlCtrl.dispose();
      descCtrl.dispose();
      modelCtrl.dispose();
    }
  }

  Future<void> _toggleLike(String artId) async {
    try {
      await widget.repository.toggleCharacterArtLike(artId);
      if (mounted) await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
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
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _uploadArt,
        icon: const Icon(Icons.upload_rounded),
        label: const Text('Submit art'),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Padding(
                    padding: const EdgeInsets.all(Space.page),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        EmptyPanel(
                          icon: Icons.cloud_off_rounded,
                          title: 'Could not load gallery',
                          message: context.l10n.syncCommunityFailure(_error!),
                        ),
                        const SizedBox(height: Space.md),
                        Wrap(
                          spacing: Space.sm,
                          children: [
                            FilledButton.tonal(
                              onPressed: _load,
                              child: const Text('Retry'),
                            ),
                            OutlinedButton(
                              onPressed: () async {
                                await showSyncAndBackupConfig(context);
                                if (mounted) await _load();
                              },
                              child: const Text('Configure Supabase'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : _items.isEmpty
                ? const EmptyPanel(
                    icon: Icons.palette_outlined,
                    title: 'No approved character art yet',
                    message: 'Your Supabase character_art gallery has no approved submissions yet.',
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(
                      Space.page,
                      Space.sm,
                      Space.page,
                      96,
                    ),
                    children: [
                      for (final art in _items) ...[
                        Material(
                          color: colors.surfaceContainerLow,
                          borderRadius: Space.card,
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (art.imageUrl.isNotEmpty)
                                SizedBox(
                                  height: 220,
                                  child: Image.network(
                                    art.imageUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => ColoredBox(
                                      color: colors.surfaceContainerHighest,
                                      child: const Center(
                                        child: Icon(
                                          Icons.broken_image_outlined,
                                          size: 40,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              Padding(
                                padding: const EdgeInsets.all(Space.md),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      art.characterName,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    Text(
                                      art.bookTitle,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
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
                                            'By ${art.submitterUsername.isEmpty ? 'Community' : art.submitterUsername}'
                                            '${art.aiModel.isNotEmpty ? ' · ${art.aiModel}' : ''}',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                ),
                                          ),
                                        ),
                                        TextButton.icon(
                                          onPressed: () => _toggleLike(art.id),
                                          icon: Icon(
                                            art.likedByMe
                                                ? Icons.favorite_rounded
                                                : Icons.favorite_border_rounded,
                                            size: 18,
                                          ),
                                          label: Text('${art.likesCount}'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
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
