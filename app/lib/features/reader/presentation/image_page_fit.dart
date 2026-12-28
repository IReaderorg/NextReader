part of 'image_viewer.dart';

enum _PageFit {
  contain,
  width,
  height;

  static _PageFit fromLayout(String fit) => switch (fit) {
    'width' => _PageFit.width,
    'height' => _PageFit.height,
    _ => _PageFit.contain,
  };

  String label(AppStrings s) => switch (this) {
    _PageFit.contain => s.readingFlowFitPage,
    _PageFit.width => s.readingFlowFitWidth,
    _PageFit.height => s.readingFlowFitHeight,
  };
}

// A landscape image gains space from a quarter turn only in portrait.
int _portraitTurn(Size viewport, int preference) =>
    !viewport.isEmpty &&
        viewport.width < viewport.height &&
        (preference == 1 || preference == -1)
    ? preference
    : 0;

extension _PageGeometry on ImageChapterViewerState {
  double? _pageRatio(int page, {bool? trimmed}) {
    if (_unknownSize(page, trimmed: trimmed)) return _learned[page];
    final item = widget.pictures.images.items[page];
    return item.height / item.width;
  }

  int _pageTurn(int page, Size viewport, {int? preference}) {
    if (preference == null && widget.options.splitWidePage) return 0;
    final turn = _portraitTurn(
      viewport,
      preference ?? widget.options.imageQuarterTurn,
    );
    if (turn == 0 || _strip != null) return 0;
    final ratio = _pageRatio(page);
    return ratio != null && ratio > 0 && ratio < 1 ? turn : 0;
  }

  bool _splitPage(int page, Size viewport) {
    if (!widget.options.splitWidePage ||
        _strip != null ||
        viewport.isEmpty ||
        viewport.width >= viewport.height ||
        page < 0 ||
        page >= _count) {
      return false;
    }
    final ratio = _pageRatio(page);
    return ratio != null && ratio > 0 && ratio < 1;
  }

  Matrix4 _halfTransform(bool second) {
    final size = widget.size;
    final page = _location.value.page;
    if (!_splitPage(page, size)) return Matrix4.identity();
    final art = _artBounds(page);
    if (art.isEmpty) return Matrix4.identity();
    final scale = math.min(
      2 * size.width / art.width,
      size.height / art.height,
    );
    return _fitTransform(
      _PageFit.contain,
      manualScale: scale.clamp(1.0, 2.0),
      focal: Offset(_rightFirst != second ? .75 : .25, .5),
    );
  }

  // Match the centered row and gutter-facing image alignments in _pagedContent.
  Rect _artBounds(int page) {
    final size = widget.size;
    final viewport = Offset.zero & size;
    final strip = _strip;
    if (strip != null) {
      // The grid is centered horizontally (including its tablet width cap)
      // and starts at the top even when the entire strip fits on screen.
      return Rect.fromLTWH(
        (size.width - strip.width) / 2,
        0,
        strip.width,
        math.min(size.height, strip.offsets.last),
      );
    }
    if (size.isEmpty || page < 0 || page >= _count) {
      return viewport;
    }

    final spread = _spread(page);
    final first = _first(spread);
    final last = _last(spread);
    final art = _panelArt(first, size, first, last, _rtl);
    if (first == last) return art;
    return art.expandToInclude(_panelArt(last, size, first, last, _rtl));
  }

  Rect _panelArt(
    int page,
    Size viewport,
    int first,
    int last,
    bool rtl, {
    int? turn,
  }) {
    var slot = Offset.zero & viewport;
    if (viewport.isEmpty || page < 0 || page >= _count) return slot;
    var alignment = Alignment.center;
    if (first != last) {
      final left = (page == first) != rtl;
      final width = _panelWidth(page, viewport);
      final other = _panelWidth(page == first ? last : first, viewport);
      final inset = (viewport.width - width - other - Space.xs) / 2;
      final x = left ? inset : viewport.width - inset - width;
      slot = Rect.fromLTWH(x, 0, width, viewport.height);
      alignment = left ? Alignment.centerRight : Alignment.centerLeft;
    }
    var ratio = _pageRatio(page);
    if (ratio == null || !ratio.isFinite || ratio <= 0) return slot;
    if (first == last && (turn ?? _pageTurn(page, viewport)) != 0) {
      ratio = 1 / ratio;
    }
    final width = math.min(slot.width, slot.height / ratio);
    return alignment.inscribe(Size(width, width * ratio), slot);
  }

  Matrix4? _panelFocus(int page) {
    final size = widget.size;
    if (!_paired || size.isEmpty || page < 0 || page >= _count) return null;
    final spread = _spread(_location.value.page);
    final first = _first(spread);
    final last = _last(spread);
    if (first == last || page < first || page > last) return null;
    final panel = _panelArt(page, size, first, last, _rtl);
    final art = _artBounds(page);
    if (panel.isEmpty || art.isEmpty) return null;

    final manual = _manualZoom ? _zoom.value.getMaxScaleOnAxis() : 1.0;
    final scale = math.max(manual, size.width / panel.width).clamp(1.0, 4.0);
    // At higher magnification start at the panel's leading edge and top.
    final halfWidth = math.min(panel.width, size.width / scale) / 2;
    final x = _rtl ? panel.right - halfWidth : panel.left + halfWidth;
    final y = panel.top + math.min(panel.height, size.height / scale) / 2;
    return _fitTransform(
      _PageFit.width,
      manualScale: scale,
      focal: Offset((x - art.left) / art.width, (y - art.top) / art.height),
    );
  }

  ({double minX, double maxX, double minY, double maxY}) _panLimits(
    double scale,
  ) => _limitsFor(_artBounds(_location.value.page), scale);

  ({double minX, double maxX, double minY, double maxY}) _limitsFor(
    Rect art,
    double scale,
  ) {
    // Bounds are translations in viewport pixels, after scaling the art.
    (double, double) axis(double start, double end, double extent) {
      final min = extent - end * scale;
      final max = -start * scale;
      if (min <= max) return (min, max);
      final centered = ((min + max) / 2).clamp((1 - scale) * extent, 0.0);
      return (centered, centered);
    }

    final (minX, maxX) = axis(art.left, art.right, widget.size.width);
    final (minY, maxY) = axis(art.top, art.bottom, widget.size.height);
    return (minX: minX, maxX: maxX, minY: minY, maxY: maxY);
  }

  Matrix4 _fitTransform(
    _PageFit fit, {
    Offset? focal,
    double? manualScale,
    bool end = false,
  }) {
    final size = widget.size;
    final art = _artBounds(_location.value.page);
    if (art.isEmpty || size.isEmpty) return Matrix4.identity();
    final requested = switch (fit) {
      _PageFit.contain => 1.0,
      _PageFit.width => size.width / art.width,
      _PageFit.height => size.height / art.height,
    };
    final scale = (manualScale ?? requested).clamp(1.0, 4.0);
    if (scale <= 1.001) return Matrix4.identity();
    final limits = _limitsFor(art, scale);
    var x = _rtl != end ? limits.minX : limits.maxX;
    var y = end ? limits.minY : limits.maxY;
    if (focal != null && focal.isFinite) {
      x = (size.width / 2 - (art.left + focal.dx * art.width) * scale).clamp(
        limits.minX,
        limits.maxX,
      );
      y = (size.height / 2 - (art.top + focal.dy * art.height) * scale).clamp(
        limits.minY,
        limits.maxY,
      );
    }
    return Matrix4.diagonal3Values(scale, scale, 1)..setTranslationRaw(x, y, 0);
  }
}
