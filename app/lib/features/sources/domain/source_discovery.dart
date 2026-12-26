import 'source.dart';

typedef DiscoveryOption = ({String key, String kind, String label});
typedef DiscoverySchema = ({
  List<DiscoveryOption> sections,
  List<DiscoveryOption> facets,
  List<DiscoveryOption> sorts,
  List<DiscoveryOption> variants,
  List<DiscoveryOption> editions,
});

extension DiscoverySection on DiscoveryOption {
  bool get needsQuery => switch (kind) {
    'search' || 'suggest' || 'externalId' || 'directLink' => true,
    _ => false,
  };

  bool availableFor({required bool book}) => switch (kind) {
    'author' ||
    'related' ||
    'franchise' ||
    'order' ||
    'editions' ||
    'groups' ||
    'servers' ||
    'schedule' => book,
    'creator' || 'studio' || 'cast' || 'collection' => true,
    'home' ||
    'popular' ||
    'latest' ||
    'trending' ||
    'ranking' ||
    'recommendations' ||
    'calendar' ||
    'tags' ||
    'genres' ||
    'search' ||
    'suggest' ||
    'externalId' ||
    'directLink' => !book,
    _ => false,
  };
}

typedef DiscoverySelection = ({
  List<String> include,
  List<String> exclude,
  String? sort,
  String? variant,
  String? preferredEdition,
});

const DiscoverySelection defaultDiscoverySelection = (
  include: <String>[],
  exclude: <String>[],
  sort: null,
  variant: null,
  preferredEdition: null,
);

typedef DiscoveryRequest = ({
  String section,
  String? query,
  Uri? bookUrl,
  String? target,
  DiscoverySelection selection,
  String? cursor,
});

/// Source actions target another declared section. The opaque target is not a
/// browser address, local route or permission to invoke a device operation.
typedef DiscoveryAction = ({
  String section,
  String label,
  String? target,
  Uri? bookUrl,
});
typedef DiscoveryItem = ({
  String key,
  String kind,
  RemoteBook book,
  Uri? chapterUrl,
  String? episodeKey,
  String? relation,
  String? edition,
  String? summary,
  DateTime? releaseAt,
  int? position,
});
typedef DiscoveryPage = ({
  List<DiscoveryItem> items,
  List<String> suggestions,
  List<DiscoveryAction> actions,
  String? nextCursor,
});

typedef DiscoveryQuery = ({
  Future<DiscoveryPage> result,
  Future<void> Function() cancel,
});

abstract interface class SourceDiscovery {
  Future<DiscoverySchema> discoverySchema(Source source);
  DiscoveryQuery discover(
    Source source,
    DiscoveryRequest request, {
    required bool Function() approved,
  });
}
