part of 'structured.dart';

/// Opaque pagination state belongs to a single installation and exact list
/// or search URL. Tokens are never used as request targets.
final class PortCursors {
  final _bySource = Expando<Map<Uri, List<String>>>();

  ({Uri url, void Function(String? next) advance})? begin(
    StructuredSource source,
    Uri base,
    int page,
  ) {
    if (page < 1) {
      throw _invalid;
    }
    final lists = _bySource[source] ??= <Uri, List<String>>{};
    if (page == 1) {
      lists.remove(base);
      if (lists.length >= 8) lists.remove(lists.keys.first);
      lists[base] = [];
    }
    final chain = lists[base];
    if (chain == null || page > chain.length + 1) {
      return null;
    }
    final previous = page == 1 ? null : chain[page - 2];
    final url = previous == null
        ? base
        : base.replace(
            queryParameters: {...base.queryParameters, 'cursor': previous},
          );
    void advance(String? next) {
      if (lists[base] != chain ||
          chain.length < page - 1 ||
          previous != null && chain[page - 2] != previous) {
        return;
      }
      if (next != null && chain.take(page - 1).contains(next)) {
        throw _invalid;
      }
      if (chain.length >= page && chain[page - 1] == next) {
        return;
      }
      chain.length = page - 1;
      if (next != null && chain.length < 64) chain.add(next);
    }

    return (url: url, advance: advance);
  }
}
