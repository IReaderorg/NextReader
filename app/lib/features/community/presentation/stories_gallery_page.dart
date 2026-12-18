import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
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
  CommunityState? _state;
  String _genre = 'All';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final next = await widget.repository.load();
    if (mounted) setState(() => _state = next);
  }

  Future<void> _publish() async {
    final titleCtrl = TextEditingController();
    final genreCtrl = TextEditingController(text: 'Fantasy');
    final synopsisCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Publish Community Story'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('story-title'),
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Story title'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('story-genre'),
                controller: genreCtrl,
                decoration: const InputDecoration(labelText: 'Genre'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('story-synopsis'),
                controller: synopsisCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Short synopsis'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('story-body'),
                controller: bodyCtrl,
                maxLines: 5,
                decoration: const InputDecoration(labelText: 'Story chapter'),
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
      final next = await widget.repository.publishStory(
        title: titleCtrl.text,
        genre: genreCtrl.text,
        synopsis: synopsisCtrl.text,
        body: bodyCtrl.text,
      );
      if (!mounted) return;
      setState(() => _state = next);
      final latest = next.stories.first;
      notify(
        context,
        latest.status == ModerationStatus.approved
            ? 'Story published live.'
            : 'Story submitted for moderation review.',
      );
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      titleCtrl.dispose();
      genreCtrl.dispose();
      synopsisCtrl.dispose();
      bodyCtrl.dispose();
    }
  }

  Future<void> _toggleLike(String id) async {
    final next = await widget.repository.toggleStoryLike(id);
    if (mounted) setState(() => _state = next);
  }

  void _openReader(CommunityStory story) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(story.title)),
          body: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Space.page),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${story.authorName} (${story.authorHandle}) · ${story.genre}',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      if (story.synopsis.isNotEmpty) ...[
                        const SizedBox(height: Space.sm),
                        Text(
                          story.synopsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                      const Divider(height: Space.xl),
                      SelectableText(
                        story.body,
                        style: Theme.of(context).textTheme.bodyLarge
                            ?.copyWith(fontFamily: 'Lora', height: 1.7),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Community Stories'),
        actions: [
          IconButton(
            tooltip: 'Publish story',
            icon: const Icon(Icons.edit_note_rounded),
            onPressed: state == null ? null : _publish,
          ),
        ],
      ),
      floatingActionButton: state == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _publish,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Publish story'),
            ),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Builder(
                    builder: (context) {
                      final visible = [
                        for (final story in state.stories)
                          if (story.status == ModerationStatus.approved ||
                              story.authorHandle == state.profile.handle ||
                              state.profile.role.canModerateContent)
                            story,
                      ];
                      final genres = <String>{
                        'All',
                        for (final s in visible) s.genre,
                      };
                      final filtered = _genre == 'All'
                          ? visible
                          : visible.where((s) => s.genre == _genre).toList();
                      return ListView(
                        padding: const EdgeInsets.fromLTRB(
                          Space.page,
                          Space.sm,
                          Space.page,
                          96,
                        ),
                        children: [
                          Wrap(
                            spacing: Space.xs,
                            runSpacing: Space.xs,
                            children: [
                              for (final g in genres)
                                ChoiceChip(
                                  label: Text(g),
                                  selected: _genre == g,
                                  onSelected: (_) => setState(() => _genre = g),
                                ),
                            ],
                          ),
                          const SizedBox(height: Space.md),
                          if (filtered.isEmpty)
                            const EmptyPanel(
                              title: 'No community stories yet',
                              message: 'Publish a short story to share it with the community.',
                            )
                          else
                            for (final story in filtered) ...[
                              Material(
                                color: colors.surfaceContainerLow,
                                borderRadius: Space.card,
                                child: InkWell(
                                  borderRadius: Space.card,
                                  onTap: () => _openReader(story),
                                  child: Padding(
                                    padding: const EdgeInsets.all(Space.lg),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                story.title,
                                                style: theme
                                                    .textTheme
                                                    .titleMedium
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                              ),
                                            ),
                                            Chip(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              label: Text(story.genre),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${story.authorName} · ${story.authorHandle}'
                                          '${story.status != ModerationStatus.approved ? ' · ${story.status.label}' : ''}',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                        if (story.synopsis.isNotEmpty) ...[
                                          const SizedBox(height: Space.sm),
                                          Text(
                                            story.synopsis,
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodyMedium,
                                          ),
                                        ],
                                        const SizedBox(height: Space.sm),
                                        Row(
                                          children: [
                                            TextButton.icon(
                                              onPressed: () =>
                                                  _toggleLike(story.id),
                                              icon: Icon(
                                                story.likedByMe
                                                    ? Icons.favorite_rounded
                                                    : Icons
                                                          .favorite_border_rounded,
                                                size: 18,
                                              ),
                                              label: Text('${story.likes}'),
                                            ),
                                            const Spacer(),
                                            FilledButton.tonal(
                                              onPressed: () =>
                                                  _openReader(story),
                                              child: const Text('Read'),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: Space.md),
                            ],
                        ],
                      );
                    },
                  ),
                ),
              ),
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
  static const _swatches = <({String label, int hex})>[
    (label: 'Harbor Blue', hex: 0xFF1F4E79),
    (label: 'Warm Gold', hex: 0xFF7A561A),
    (label: 'Forest Ink', hex: 0xFF1F513A),
    (label: 'Crimson Dusk', hex: 0xFF7D243A),
    (label: 'Midnight Violet', hex: 0xFF3A2E6E),
  ];

  CommunityState? _state;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final next = await widget.repository.load();
    if (mounted) setState(() => _state = next);
  }

  Future<void> _uploadArt() async {
    final characterCtrl = TextEditingController();
    final novelCtrl = TextEditingController();
    final styleCtrl = TextEditingController(text: 'Painterly');
    final captionCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    var accentHex = _swatches.first.hex;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Upload Character Art'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('art-character'),
                  controller: characterCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Character name',
                  ),
                ),
                const SizedBox(height: Space.sm),
                TextField(
                  key: const ValueKey('art-novel'),
                  controller: novelCtrl,
                  decoration: const InputDecoration(labelText: 'Novel title'),
                ),
                const SizedBox(height: Space.sm),
                TextField(
                  controller: styleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Art style (e.g. Painterly, Ink & Gold)',
                  ),
                ),
                const SizedBox(height: Space.sm),
                TextField(
                  controller: captionCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Caption'),
                ),
                const SizedBox(height: Space.sm),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'HTTPS artwork URL (optional)',
                    hintText: 'Leave blank for styled portrait card',
                  ),
                ),
                const SizedBox(height: Space.md),
                Wrap(
                  spacing: Space.xs,
                  runSpacing: Space.xs,
                  children: [
                    for (final swatch in _swatches)
                      ChoiceChip(
                        label: Text(swatch.label),
                        selected: accentHex == swatch.hex,
                        onSelected: (_) =>
                            setDialogState(() => accentHex = swatch.hex),
                      ),
                  ],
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
                child: const Text('Submit art'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted) return;
      final next = await widget.repository.submitCharacterArt(
        characterName: characterCtrl.text,
        novelTitle: novelCtrl.text,
        styleTag: styleCtrl.text,
        caption: captionCtrl.text,
        accentHex: accentHex,
        imageUrl: urlCtrl.text,
      );
      if (!mounted) return;
      setState(() => _state = next);
      final latest = next.artItems.first;
      notify(
        context,
        latest.status == ModerationStatus.approved
            ? 'Character art added to gallery.'
            : 'Character art submitted for moderation review.',
      );
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      characterCtrl.dispose();
      novelCtrl.dispose();
      styleCtrl.dispose();
      captionCtrl.dispose();
      urlCtrl.dispose();
    }
  }

  Future<void> _toggleLike(String id) async {
    final next = await widget.repository.toggleArtLike(id);
    if (mounted) setState(() => _state = next);
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Character Art Gallery'),
        actions: [
          IconButton(
            tooltip: 'Upload art',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: state == null ? null : _uploadArt,
          ),
        ],
      ),
      floatingActionButton: state == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _uploadArt,
              icon: const Icon(Icons.upload_rounded),
              label: const Text('Upload art'),
            ),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Builder(
                    builder: (context) {
                      final visible = [
                        for (final art in state.artItems)
                          if (art.status == ModerationStatus.approved ||
                              art.artistHandle == state.profile.handle ||
                              state.profile.role.canModerateContent)
                            art,
                      ];
                      if (visible.isEmpty) {
                        return const EmptyPanel(
                          title: 'Gallery is empty',
                          message: 'Upload character artwork to start the community gallery.',
                        );
                      }
                      return ListView(
                        padding: const EdgeInsets.fromLTRB(
                          Space.page,
                          Space.sm,
                          Space.page,
                          96,
                        ),
                        children: [
                          for (final art in visible) ...[
                            Material(
                              color: colors.surfaceContainerLow,
                              borderRadius: Space.card,
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(
                                    height: 148,
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          Color(art.accentHex),
                                          Color(art.accentHex)
                                              .withValues(alpha: .65),
                                        ],
                                      ),
                                    ),
                                    padding: const EdgeInsets.all(Space.lg),
                                    child: Row(
                                      children: [
                                        CircleAvatar(
                                          radius: 34,
                                          backgroundColor: Colors.white
                                              .withValues(alpha: .18),
                                          foregroundColor: Colors.white,
                                          child: Text(
                                            art.characterName
                                                .trim()
                                                .characters
                                                .first
                                                .toUpperCase(),
                                            style: theme
                                                .textTheme
                                                .headlineMedium
                                                ?.copyWith(color: Colors.white),
                                          ),
                                        ),
                                        const SizedBox(width: Space.md),
                                        Expanded(
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                art.characterName,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme
                                                    .textTheme
                                                    .titleLarge
                                                    ?.copyWith(
                                                      color: Colors.white,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                              ),
                                              Text(
                                                art.novelTitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      color: Colors.white70,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.all(Space.md),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        if (art.caption.isNotEmpty)
                                          Text(
                                            art.caption,
                                            style: theme.textTheme.bodyMedium,
                                          ),
                                        const SizedBox(height: Space.xs),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'By ${art.artistName} (${art.artistHandle}) · ${art.styleTag}'
                                                '${art.status != ModerationStatus.approved ? ' · ${art.status.label}' : ''}',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: colors
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ),
                                            TextButton.icon(
                                              onPressed: () =>
                                                  _toggleLike(art.id),
                                              icon: Icon(
                                                art.likedByMe
                                                    ? Icons.favorite_rounded
                                                    : Icons
                                                          .favorite_border_rounded,
                                                size: 18,
                                              ),
                                              label: Text('${art.likes}'),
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
                      );
                    },
                  ),
                ),
              ),
            ),
    );
  }
}
