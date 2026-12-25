enum SharingAction { lookup, download, save, share }

enum SharingIssue {
  unconfigured,
  changed,
  exists,
  denied,
  invalid,
  unavailable,
  partial,
}

final class SharingFailure implements Exception {
  const SharingFailure(this.issue, [this.cause]);
  final SharingIssue issue;
  final Object? cause;
}

final class SharingOptions {
  const SharingOptions({
    this.language = '',
    this.contributor = '',
    this.minimumRating = 0,
    this.askCommunityFirst = false,
    this.offerContribution = false,
    this.autoShare = false,
    this.aiOnly = true,
    this.showContributorBadge = true,
    this.showMature = false,
  });

  final String language;
  final String contributor;
  final double minimumRating;
  final bool askCommunityFirst;
  final bool offerContribution;
  final bool autoShare;
  final bool aiOnly;
  final bool showContributorBadge;
  final bool showMature;
}

typedef SharedChapter = ({
  bool mature,
  bool unclassified,
  int bookId,
  int chapterIndex,
  int revision,
  String endpoint,
  String identity,
  String sourceIdentity,
  String savedEngine,
  String savedJob,
  String title,
  String author,
  String chapter,
  String? savedText,
  String? savedLanguage,
});

typedef SharedEdition = ({
  String id,
  String engine,
  String from,
  String to,
  double rating,
  int downloads,
  String contributor,
  String text,
  String previewHash,
});

abstract interface class SharedTranslations {
  Future<String> endpoint();
  Future<void> health(String approvedEndpoint);
  Future<SharedChapter> prepare(int bookId, int chapterIndex);

  Future<List<SharedEdition>> run(
    SharedChapter chapter, {
    required SharingAction action,
    required String target,
    required SharingOptions options,
    SharedEdition? edition,
    String? foregroundJob,
    bool Function()? stillApproved,
  });
}
