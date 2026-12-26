import '../../sources/domain/source.dart' show Source;
import '../../migration/domain/migration.dart' show MigrationRow;

typedef ProviderIdentifier = ({String scheme, String value});
typedef ProviderIdentity = ({
  String kind,
  List<String> titles,
  String? language,
  String? alias,
  List<ProviderIdentifier> externalIds,
});

abstract interface class ProviderIdentityRepository {
  Future<ProviderIdentity?> sourceIdentity(Source source, Uri book);
}

typedef ProviderMatch = ({int bookId, String key, String kind, String title});

enum ProviderLinkIssue { invalid, limit, stale, damaged, unavailable }

final class ProviderLinkFailure implements Exception {
  const ProviderLinkFailure(this.issue, [this.cause, this.operation]);

  final ProviderLinkIssue issue;
  final Object? cause;
  final String? operation;

  static ProviderLinkIssue reason(Object? error) => error is ProviderLinkFailure
      ? error.issue
      : ProviderLinkIssue.unavailable;
}

/// Metadata about a saved edition. Neither a URL nor an identifier grants
/// permission to read from a provider.
final class ProviderEdition {
  const ProviderEdition({
    this.key = '',
    required this.kind,
    required this.title,
    this.language = '',
    this.translationGroup = '',
    this.preferred = false,
    this.sourceId,
    this.bookUrl,
    this.localBookId,
    this.aliases = const [],
    this.externalIds = const [],
  });

  final String key, kind, title, language, translationGroup;
  final bool preferred;
  final String? sourceId, bookUrl;
  final int? localBookId;
  final List<String> aliases;
  final List<ProviderIdentifier> externalIds;

  // Reflect the selection in the draft. The engine validates and normalizes
  // the complete set again before it issues a review token.
  (String, String, String) get _scope => (
    kind.trim().toLowerCase(),
    language.trim().toLowerCase().replaceAll('_', '-'),
    translationGroup.trim().toLowerCase(),
  );

  ProviderEdition withPreference(bool value) => ProviderEdition(
    key: key,
    kind: kind,
    title: title,
    language: language,
    translationGroup: translationGroup,
    preferred: value,
    sourceId: sourceId,
    bookUrl: bookUrl,
    localBookId: localBookId,
    aliases: aliases,
    externalIds: externalIds,
  );
}

final class ProviderState {
  ProviderState({
    required this.bookId,
    required this.workKey,
    required this.revision,
    required Iterable<ProviderEdition> editions,
  }) : editions = List.unmodifiable(editions);

  final int bookId, revision;
  final String workKey;
  final List<ProviderEdition> editions;

  ProviderState edit(ProviderEdition? before, ProviderEdition? after) {
    if ((before == null && (after == null || after.key.isNotEmpty)) ||
        (before != null && !editions.contains(before)) ||
        (before != null && after != null && before.key != after.key)) {
      throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    }
    final next = <ProviderEdition>[];
    for (final item in editions) {
      if (identical(item, before)) {
        if (after != null) next.add(after);
      } else if (item.preferred &&
          after != null &&
          after.preferred &&
          item._scope == after._scope) {
        next.add(item.withPreference(false));
      } else {
        next.add(item);
      }
    }
    if (before == null && after != null) next.add(after);
    return ProviderState(
      bookId: bookId,
      workKey: workKey,
      revision: revision,
      editions: next,
    );
  }
}

/// Apply captures the original draft and its opaque receipt. The normalized
/// preview may already contain generated keys and cannot stand in for the draft.
typedef ProviderReview = ({
  ProviderState state,
  List<ProviderMatch> matches,
  Future<ProviderState> Function() apply,
});

typedef ProviderTarget = ({
  String key,
  int? localBookId,
  bool active,
  bool ambiguous,
  bool canSwitch,
});

abstract interface class ProviderTargetRepository {
  Future<List<ProviderTarget>> targets(ProviderState state);
}

abstract interface class ProviderLinksRepository {
  Future<ProviderState> load(int bookId);
  Future<ProviderReview> preview(ProviderState draft);
  Future<List<ProviderMatch>> resolve(ProviderIdentifier id);
}

typedef ProviderRecoveryPlan = ({
  int providerBookId,
  String providerTitle,
  List<MigrationRow> rows,
  int matched,
  int unmatched,
  int? nextStart,
  Future<void> Function() apply,
});

abstract interface class ProviderRecoveryRepository {
  /// Omitting an ordinal requests automatic matching. An explicit null leaves
  /// that chapter missing. The returned receipt applies only to this page.
  Future<ProviderRecoveryPlan> previewRecovery({
    required int bookId,
    required String editionKey,
    required int start,
    required Map<int, int?> choices,
  });
}

typedef ProviderOnlineRequest<T> = ({
  Future<T> result,
  Future<void> Function() cancel,
});

typedef ProviderOnlinePlan = ({
  String providerTitle,
  List<MigrationRow> rows,
  List<String> targetTitles,
  int targetCount,
  int matched,
  int unmatched,
  int? nextStart,
  ProviderOnlineRequest<void> Function(
    List<int> indices,
    bool Function() approved,
  )
  apply,
});

abstract interface class ProviderOnlineRepository {
  ProviderOnlineRequest<ProviderOnlinePlan> previewOnline({
    required Source source,
    required int bookId,
    required String editionKey,
    required int start,
    required Map<int, int?> choices,
    required bool Function() approved,
  });
}
