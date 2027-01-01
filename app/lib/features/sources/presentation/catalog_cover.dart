import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../../downloads/download_services.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/source.dart';

// Widget diagnostics can include keys. Keep private book and image URLs out
// of those descriptions while preserving complete identity comparisons.
final class _CoverKey extends ValueKey<Object> {
  const _CoverKey(super.value);

  @override
  String toString() => runtimeType.toString();
}

class CatalogCover extends StatefulWidget {
  const CatalogCover({
    super.key,
    required this.source,
    required this.book,
    this.missingLabel,
    this.allowTapRetry = false,
  });
  final Source source;
  final Uri book;
  final Widget? missingLabel;
  final bool allowTapRetry;

  @override
  State<CatalogCover> createState() => _CatalogCoverState();
}

class _CatalogCoverState extends State<CatalogCover> {
  static const _maxAutoRetries = 2;
  int _retryAttempt = 0;
  int _autoRetries = 0;
  bool _failed = false;
  Object? _lastBaseIdentity;
  ValueListenable<bool>? _scrolling;

  void _listenScroll(ValueListenable<bool>? next) {
    if (identical(_scrolling, next)) return;
    _scrolling?.removeListener(_onScrollChanged);
    _scrolling = next;
    _scrolling?.addListener(_onScrollChanged);
  }

  void _onScrollChanged() {
    if (_scrolling?.value == false &&
        _failed &&
        _autoRetries < _maxAutoRetries &&
        mounted) {
      _autoRetries++;
      _retry();
    }
  }

  void _retry() {
    if (!mounted) return;
    setState(() {
      _failed = false;
      _retryAttempt++;
    });
  }

  @override
  void dispose() {
    _listenScroll(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()!
        .downloads;
    final covers = downloads.covers;
    _listenScroll(Scrollable.maybeOf(context)?.position.isScrollingNotifier);
    return StreamBuilder<void>(
      stream: downloads.registry.changes,
      builder: (context, _) => StreamBuilder<void>(
        stream: covers?.sessionChanges(widget.source),
        builder: (context, _) {
          final entry = downloads.registry.find(widget.source.id);
          final image =
              entry != null &&
                  entry.enabled &&
                  identical(entry.source, widget.source)
              ? covers?.imageFor(widget.source, widget.book)
              : null;
          final sessionRev = covers?.sessionRevision(widget.source);
          final baseIdentity = (
            downloads,
            entry,
            widget.source,
            widget.book,
            image,
            sessionRev,
          );
          if (_lastBaseIdentity != baseIdentity) {
            _lastBaseIdentity = baseIdentity;
            _failed = false;
            _autoRetries = 0;
          }
          final identity = _CoverKey((baseIdentity, _retryAttempt));
          final cached = image == null
              ? null
              : downloads.cachedCover(widget.source, widget.book);
          return LayoutBuilder(
            key: identity,
            builder: (view, box) {
              final artwork = BookArtwork(
                identity: identity,
                seed: widget.book.hashCode,
                width: box.maxWidth,
                missingLabel: widget.missingLabel,
                initialBytes: cached,
                load: image == null
                    ? null
                    : () async {
                        final Uint8List? bytes = await downloads.previewCover(
                          widget.source,
                          widget.book,
                          visible: () => view.mounted,
                        );
                        if (mounted && _lastBaseIdentity == baseIdentity) {
                          final failedNow = bytes == null;
                          if (_failed != failedNow) {
                            setState(() => _failed = failedNow);
                          }
                        }
                        return bytes;
                      },
              );
              if (!widget.allowTapRetry) return artwork;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _failed && image != null ? _retry : null,
                child: artwork,
              );
            },
          );
        },
      ),
    );
  }
}
