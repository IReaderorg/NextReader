part of 'stories_gallery_page.dart';

/// The engine supplies a bounded thumbnail for an approved gallery item.
class _CommunityArtwork extends StatefulWidget {
  const _CommunityArtwork({
    super.key,
    required this.art,
    required this.load,
    required this.release,
  });

  final CharacterArtItem art;
  final Future<Uint8List?> Function(CharacterArtItem) load;
  final void Function(CharacterArtItem, Future<Uint8List?>) release;

  @override
  State<_CommunityArtwork> createState() => _CommunityArtworkState();
}

class _CommunityArtworkState extends State<_CommunityArtwork> {
  Future<Uint8List?>? _thumbnail;

  @override
  void didUpdateWidget(_CommunityArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.art.id != widget.art.id ||
        oldWidget.art.imageUrl != widget.art.imageUrl ||
        oldWidget.art.thumbnailUrl != widget.art.thumbnailUrl ||
        oldWidget.load != widget.load) {
      if (_thumbnail case final task?) oldWidget.release(oldWidget.art, task);
      _thumbnail = null;
    }
  }

  @override
  void dispose() {
    if (_thumbnail case final task?) widget.release(widget.art, task);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!TickerMode.of(context) || ModalRoute.isCurrentOf(context) != true) {
      return const SizedBox.expand();
    }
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
            if (ModalRoute.isCurrentOf(context) != true) return;
            if (_thumbnail case final task?) widget.release(widget.art, task);
            setState(() => _thumbnail = null);
          },
        ),
      ),
    );
    return FutureBuilder<Uint8List?>(
      future: _thumbnail ??= widget.load(widget.art),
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
