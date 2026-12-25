import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../security/presentation/covered_art.dart';
import '../domain/library.dart';

/// Shared by library, resume, history, and book details.
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.book,
    required this.library,
    required double this.width,
    this.missingLabel,
  });

  /// BookTile already sizes and clips the cover together with its overlays.
  const BookCover.inTile({
    super.key,
    required this.book,
    required this.library,
    this.missingLabel,
  }) : width = null;

  final Book book;
  final LibraryRepository library;
  final double? width;
  final Widget? missingLabel;

  @override
  Widget build(BuildContext context) {
    if (width == null && !book.hasCover) {
      return MissingBookCover(seed: book.id, label: missingLabel);
    }
    return BookArtwork(
      identity: (
        library,
        book.id,
        book.hasCover,
        book.fetchedAt,
        book.lastUpdated,
      ),
      seed: book.id,
      width: width,
      missingLabel: missingLabel,
      load: book.hasCover ? () => library.cover(book.id) : null,
    );
  }
}

/// Keep the last load through unrelated layout changes. A different book,
/// installation or image URL gets a new request and a fresh fallback.
class BookArtwork extends StatefulWidget {
  const BookArtwork({
    super.key,
    required this.identity,
    required this.seed,
    required this.width,
    this.missingLabel,
    this.load,
  });
  final Object identity;
  final int seed;

  /// A null width fills a tight, already rounded tile.
  final double? width;
  final Widget? missingLabel;
  final Future<Uint8List?> Function()? load;

  @override
  State<BookArtwork> createState() => _BookArtworkState();
}

class _BookArtworkState extends State<BookArtwork> {
  Future<Uint8List?>? _bytes;
  bool _waiting = false;

  @override
  void didUpdateWidget(BookArtwork old) {
    super.didUpdateWidget(old);
    if (old.identity != widget.identity) _bytes = null;
  }

  // Image.memory defers decoding during a fling. Avoid starting the earlier
  // library read for tiles that scroll out of the cache before it slows.
  void _retry(Duration _) {
    if (!mounted || !_waiting) return;
    if (Scrollable.recommendDeferredLoadingForContext(context)) {
      WidgetsBinding.instance.scheduleFrameCallback(_retry);
      return;
    }
    // Let layout discard a departing tile or supply its new book first.
    setState(() => _waiting = false);
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    final fallback = MissingBookCover(
      seed: widget.seed,
      label: widget.missingLabel,
    );
    final load = widget.load;
    if (_bytes == null && load != null) {
      if (w == null) {
        if (!TickerMode.valuesOf(context).enabled) {
          _waiting = false;
          return fallback;
        }
        if (Scrollable.recommendDeferredLoadingForContext(context) &&
            !MediaQuery.accessibleNavigationOf(context)) {
          if (!_waiting) {
            _waiting = true;
            WidgetsBinding.instance.scheduleFrameCallback(_retry);
          }
          return fallback;
        }
      }
      _waiting = false;
      _bytes = load();
    }
    if (w == null) {
      // Only a stored image needs the tile's width for its decode budget.
      if (_bytes == null) return fallback;
      return LayoutBuilder(builder: (_, box) => _image(box.maxWidth, fallback));
    }
    return Container(
      width: w,
      height: w * Space.coverRatio,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: Space.book),
      child: _bytes == null ? fallback : _image(w, fallback),
    );
  }

  Widget _image(double width, Widget fallback) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null || snapshot.connectionState != ConnectionState.done) {
        return fallback;
      }
      return CoveredArt(
        key: ValueKey(widget.identity),
        child: Image.memory(
          bytes,
          fit: BoxFit.cover,
          cacheWidth:
              ReadingScope.maybeOf(context)?.coverDecodeBudget(
                width,
                MediaQuery.devicePixelRatioOf(context),
              ) ??
              (width * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
                1,
                ThumbnailQuality.high.maxPixels,
              ),
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    },
  );
}

/// Port of IReader's MissingBookCover. The same book keeps its artwork across screens.
class MissingBookCover extends StatelessWidget {
  const MissingBookCover({super.key, required this.seed, this.label});
  final int seed;
  final Widget? label;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sky = switch (seed % 5) {
      0 => colors.primaryContainer,
      1 => colors.tertiaryContainer,
      2 => colors.secondaryContainer,
      3 => Color.lerp(colors.primary, colors.tertiaryContainer, .55)!,
      _ => Color.lerp(colors.secondary, colors.primaryContainer, .65)!,
    };
    return CustomPaint(
      isComplex: true,
      willChange: false,
      painter: _Horizon(sky, seed, MediaQuery.disableAnimationsOf(context)),
      child: label == null
          ? null
          : Align(alignment: AlignmentDirectional.bottomStart, child: label),
    );
  }
}

class _Horizon extends CustomPainter {
  const _Horizon(this.sky, this.seed, this.simple);
  final Color sky;
  final int seed;
  final bool simple;
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final variant = (seed % 7) / 6;
    final area = Offset.zero & size;
    canvas.drawRect(area, Paint()..color = sky);
    if (!simple) {
      canvas.drawRect(
        area,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00ffffff), Color(0x57ffffff)],
          ).createShader(area),
      );
    }
    canvas.drawCircle(
      Offset(w * (.24 + .52 * variant), h * (.34 + .1 * (seed % 2))),
      size.shortestSide * .13,
      Paint()..color = const Color(0xccffffff),
    );
    final distance = Path()
      ..moveTo(0, h * .52)
      ..cubicTo(w * .33, h * (.54 - .4 * variant), w * .64, h * .68, w, h * .4)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      distance,
      Paint()..color = Color.lerp(sky, Colors.black, .17)!,
    );
    final ridge = Path()
      ..moveTo(0, h * (.41 + .22 * variant))
      ..cubicTo(
        w * .26,
        h * .62,
        w * .54,
        h * .44,
        w,
        h * (.72 - .24 * variant),
      )
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      ridge,
      Paint()..color = Color.lerp(sky, Colors.black, .52)!,
    );
  }

  @override
  bool shouldRepaint(_Horizon old) =>
      old.seed != seed || old.sky != sky || old.simple != simple;
}
