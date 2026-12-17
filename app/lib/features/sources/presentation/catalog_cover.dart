import 'package:flutter/widgets.dart';

import '../../downloads/download_services.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/source.dart';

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
    final downloads = DownloadScope.of(context);
    final image = downloads.covers?.imageFor(source, book);
    return LayoutBuilder(
      builder: (context, box) => BookArtwork(
        identity: (downloads, source, book, image),
        seed: book.hashCode,
        width: box.maxWidth,
        missingLabel: missingLabel,
        load: image == null ? null : () => downloads.previewCover(source, book),
      ),
    );
  }
}
