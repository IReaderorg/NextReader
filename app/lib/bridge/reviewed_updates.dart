import '../features/library/domain/library.dart' show ReviewedUpdate;
import 'wire.dart' as wire;

/// Keep exactly the same displayed revision for flags, dismissal and downloads.
List<wire.ReviewedUpdate> reviewedUpdateRows(List<ReviewedUpdate> entries) => [
  for (final entry in entries)
    wire.ReviewedUpdate(
      bookId: entry.bookId,
      index: entry.index,
      revision: entry.revision,
      bookmarked: entry.bookmarked,
    ),
];
