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
  ScrollPosition? _scroll;
  bool _enabled = false, _visible = false, _scheduled = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.resumed) {
        _onIdle();
      } else if (_visible) {
        setState(() => _visible = false);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(_scroll, position)) {
      _scroll?.isScrollingNotifier.removeListener(_onIdle);
      _scroll = position;
      position?.isScrollingNotifier.addListener(_onIdle);
    }
    _enabled = TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) == true &&
        SecurityScope.maybeOf(context)?.hideArtwork != true &&
        ReadingScope.maybeOf(context)?.incognito != true;
    if (!_enabled) _visible = false;
    _onIdle();
  }

  // The list can retain a card just for its caption. Wait until scrolling
  // settles and the actual image intersects the viewport before requesting it.
  void _onIdle() {
    if (!_enabled || _scheduled || _scroll?.isScrollingNotifier.value == true) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !_enabled || _scroll?.isScrollingNotifier.value == true) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      final box = context.findRenderObject();
      final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      var visible = !box.size.isEmpty;
      if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        visible = visible && top < viewport.size.height && top + box.size.height > 0;
      }
      if (visible != _visible) setState(() => _visible = visible);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(_CommunityArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.art.id != widget.art.id ||
        oldWidget.art.imageUrl != widget.art.imageUrl ||
        oldWidget.art.thumbnailUrl != widget.art.thumbnailUrl ||
        oldWidget.load != widget.load) {
      if (_thumbnail case final task?) oldWidget.release(oldWidget.art, task);
      _thumbnail = null;
      _visible = false;
    }
    _onIdle();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _scroll?.isScrollingNotifier.removeListener(_onIdle);
    if (_thumbnail case final task?) widget.release(widget.art, task);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled || !_visible) {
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
