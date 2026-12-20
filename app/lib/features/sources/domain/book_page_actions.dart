/// The link the reader saw. The engine resolves it again before opening,
/// preparing and applying, including the installation and current grants.
typedef BookPageTarget = ({
  int bookId,
  int revision,
  String sourceId,
  Uri bookUrl,
});

enum BookPageAction { details, chapters }

enum BookWebCommand { back, forward, reload, stop }

/// Origins are display-safe values supplied by the session owner. A pageId
/// belongs to one verified document for this book. Invalidate it on any
/// navigation, interstitial, owner change or revocation and never reuse it.
/// The supported actions are an immutable snapshot. Progress is 0..1 or null.
typedef BookWebStatus = ({
  String currentOrigin,
  String approvedOrigin,
  String? pageId,
  bool loading,
  double? progress,
  bool canBack,
  bool canForward,
  Set<BookPageAction> actions,
});

/// A bounded preview with a one-use receipt. A chapter review is available
/// only for a complete chapter list. No page data or credentials leave the
/// native session beyond the fields the reader needs for approval.
typedef BookPageReview = ({
  String receipt,
  String title,
  String author,
  int? publicationStatus,
  int chapterCount,
});
