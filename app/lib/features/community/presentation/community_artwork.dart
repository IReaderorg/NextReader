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
  final _GalleryThumbnail? Function(CharacterArtItem) load;
  final void Function(CharacterArtItem, _GalleryThumbnail) release;

  @override
  State<_CommunityArtwork> createState() => _CommunityArtworkState();
}

class _CommunityArtworkState extends State<_CommunityArtwork>
    with WidgetsBindingObserver {
  _GalleryThumbnail? _thumbnail;
  ScrollPosition? _scroll;
  bool _enabled = false, _visible = false, _scheduled = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onIdle();
    } else if (state != AppLifecycleState.inactive) {
      setState(() => _release(widget));
    }
  }

  @override
  void didHaveMemoryPressure() {
    if (!_visible) _release(widget);
  }

  void _hide() {
    if (_visible) _thumbnail?.hide();
    _visible = false;
  }

  void _release(_CommunityArtwork owner) {
    _hide();
    if (_thumbnail case final entry?) owner.release(owner.art, entry);
    _thumbnail = null;
  }

  void _show() {
    _visible = true;
    if (!_failed) _thumbnail ??= widget.load(widget.art);
    final entry = _thumbnail;
    if (entry != null) entry.viewers++;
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
    final authorized =
        SecurityScope.maybeOf(context)?.hideArtwork != true &&
        ReadingScope.maybeOf(context)?.incognito != true &&
        widget.art.status == ModerationStatus.approved;
    final ticking = TickerMode.valuesOf(context).enabled;
    _enabled = authorized && ticking && ModalRoute.isCurrentOf(context) == true;
    if (!_enabled) {
      _hide();
      // The detail page temporarily borrows this card's exact thumbnail.
      if (!authorized || !ticking && _thumbnail?.viewers == 0) _release(widget);
    }
    _onIdle();
  }

  // The list can retain a card just for its caption. Wait until scrolling
  // settles and the actual image intersects the viewport before requesting it.
  void _onIdle() {
    if (!_enabled || _scheduled || _scroll?.isScrollingNotifier.value == true) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !_enabled || _scroll?.isScrollingNotifier.value == true) {
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      final box = context.findRenderObject();
      final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      var visible = !box.size.isEmpty;
      if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        visible =
            visible && top < viewport.size.height && top + box.size.height > 0;
      }
      if (visible != _visible) setState(visible ? _show : _hide);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(_CommunityArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.art.id != widget.art.id ||
        oldWidget.art.imageUrl != widget.art.imageUrl ||
        oldWidget.art.thumbnailUrl != widget.art.thumbnailUrl ||
        oldWidget.art.status != widget.art.status ||
        oldWidget.load != widget.load) {
      _release(oldWidget);
      _failed = false;
    }
    _onIdle();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll?.isScrollingNotifier.removeListener(_onIdle);
    _release(widget);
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
            if (!_enabled ||
                !_visible ||
                ModalRoute.isCurrentOf(context) != true) {
              return;
            }
            setState(() {
              _release(widget);
              _failed = false;
            });
            _onIdle();
          },
        ),
      ),
    );
    final entry = _thumbnail;
    if (_failed || entry == null) return unavailable();
    return FutureBuilder<Uint8List?>(
      future: entry.task,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: LoadingSpinner());
        }
        final bytes = snapshot.data;
        if (entry.retired) return const SizedBox.expand();
        if (bytes == null || bytes.isEmpty) {
          _failed = true;
          return unavailable();
        }
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          semanticLabel: s.communityArtImage(widget.art.characterName),
          errorBuilder: (_, _, _) {
            if (identical(_thumbnail, entry)) _failed = true;
            return unavailable();
          },
        );
      },
    );
  }
}
