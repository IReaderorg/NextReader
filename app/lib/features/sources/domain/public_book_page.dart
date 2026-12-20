import 'dart:typed_data';

import 'book_page_actions.dart';

/// One reader-requested public response, retained only by the engine.
/// Rust supplies exactly one bounded projection. Android receives fixed
/// inert markup with escaped text. Web receives the same text as plain
/// paragraphs. The other field is empty. Never send the original page here.
typedef PublicBookPage = ({
  String sessionId,
  String pageId,
  String origin,
  Set<BookPageAction> actions,
  Uint8List display,
  List<String> paragraphs,
});

/// Rust owns grants, identity, anonymous acquisition, limits and all parsing.
/// Preparation runs offline against the approved document. Closing revokes
/// outstanding requests and uncommitted reviews, including late completions.
abstract interface class PublicBookPagePort {
  Future<PublicBookPage> open(BookPageTarget target);
  Future<BookPageReview> prepare(
    String sessionId,
    String pageId,
    BookPageAction action,
  );
  Future<void> apply(
    String sessionId,
    String pageId,
    BookPageAction action,
    String receipt,
  );
  Future<void> discard(String sessionId, String receipt);
  Future<void> close(String sessionId);
}
