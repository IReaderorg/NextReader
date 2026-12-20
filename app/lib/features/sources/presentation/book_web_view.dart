import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../domain/book_page_actions.dart';

export '../domain/book_page_actions.dart';

/// Open only after the reader presses the book's website action. The native
/// owner checks the linked book and its permissions before loading a page.
typedef OpenBookWebView = Future<BookWebView> Function(BookPageTarget target);

/// An interactive native browser scoped to one approved book. No general
/// URL entry, scripts, cookies, HTML or challenge handoff are exposed here.
/// Map failures to SourceFailure in the platform adapter.
abstract interface class BookWebView implements ValueListenable<BookWebStatus> {
  Widget build(BuildContext context);
  Future<void> navigate(BookWebCommand command);

  /// Parse only the requested visible page in the offline engine. Reject
  /// changed pages, verification prompts and incomplete chapter lists.
  Future<BookPageReview> prepare(BookPageAction action, String pageId);

  /// Consume approval once, rechecking book, page, grant and session at commit.
  Future<void> apply(BookPageAction action, String pageId, String receipt);

  /// Safe even after a failed apply or a previous revocation.
  Future<void> discard(String receipt);

  /// Invalidate outstanding page IDs, reads and uncommitted reviews.
  void dispose();
}

/// A fixed public page has no history, reload or outbound navigation.
abstract interface class BookSnapshotView implements BookWebView {}
