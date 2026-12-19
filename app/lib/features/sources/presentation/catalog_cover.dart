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

class CatalogCover extends StatelessWidget {
  const CatalogCover({
    super.key,
    required this.source,
    required this.book,
    this.missingLabel,
  });
  final Source source;
  final Uri book;
  final Widget? missingLabel;

  @override
  Widget build(BuildContext context) {
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()!
        .downloads;
    final covers = downloads.covers;
    return StreamBuilder<void>(
      stream: downloads.registry.changes,
      builder: (context, _) => StreamBuilder<void>(
        stream: covers?.sessionChanges(source),
        builder: (context, _) {
          final entry = downloads.registry.find(source.id);
          final image =
              entry != null && entry.enabled && identical(entry.source, source)
              ? covers?.imageFor(source, book)
              : null;
          final identity = _CoverKey((
            downloads,
            entry,
            source,
            book,
            image,
            covers?.sessionRevision(source),
          ));
          return LayoutBuilder(
            key: identity,
            builder: (view, box) => BookArtwork(
              identity: identity,
              seed: book.hashCode,
              width: box.maxWidth,
              missingLabel: missingLabel,
              load: image == null
                  ? null
                  : () => downloads.previewCover(
                      source,
                      book,
                      visible: () => view.mounted,
                    ),
            ),
          );
        },
      ),
    );
  }
}
