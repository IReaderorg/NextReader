part of 'stories_gallery_page.dart';

/// The engine supplies a bounded thumbnail for an approved gallery item.
class _CommunityArtwork extends StatefulWidget {
  const _CommunityArtwork({required this.art, required this.repository});

  final CharacterArtItem art;
  final CommunityRepository repository;

  @override
  State<_CommunityArtwork> createState() => _CommunityArtworkState();
}

class _CommunityArtworkState extends State<_CommunityArtwork> {
  late Future<Uint8List?> _thumbnail;

  Future<Uint8List?> _load() async {
    try {
      return await widget.repository.artwork(widget.art.id);
    } on CommunityBackendException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _thumbnail = _load();
  }

  @override
  void didUpdateWidget(_CommunityArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.art.id != widget.art.id ||
        oldWidget.repository != widget.repository) {
      _thumbnail = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    Widget unavailable() => ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: IconButton(
          tooltip: s.retry,
          icon: Icon(
            Icons.broken_image_outlined,
            size: 40,
            semanticLabel: s.communityArtUnavailable,
          ),
          onPressed: () {
            final retry = _load();
            setState(() {
              _thumbnail = retry;
            });
          },
        ),
      ),
    );
    return FutureBuilder<Uint8List?>(
      future: _thumbnail,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) return unavailable();
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          semanticLabel: s.communityArtImage(widget.art.characterName),
          errorBuilder: (_, _, _) => unavailable(),
        );
      },
    );
  }
}
