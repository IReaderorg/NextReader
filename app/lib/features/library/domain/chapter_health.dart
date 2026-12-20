enum ChapterIssueKind { empty, tooShort, errorPage, garbled }

enum ChapterIssueReason {
  empty,
  unreadable,
  errorPage,
  html,
  replacements,
  tooShort,
}

/// Only the runtime can verify the exact local copy behind this choice.
typedef ChapterHealthRepair = ({int index, String token});

final class ChapterHealthIssue {
  const ChapterHealthIssue({
    required this.index,
    required this.title,
    required this.reason,
    required this.canRepair,
    this.repairToken,
    this.wordCount = 0,
    this.characterCount = 0,
    this.replacementCount = 0,
  });

  final int index;
  final String title;
  final ChapterIssueReason reason;
  final bool canRepair;
  final String? repairToken;
  final int wordCount;
  final int characterCount;
  final int replacementCount;

  ChapterIssueKind get kind => switch (reason) {
    ChapterIssueReason.empty ||
    ChapterIssueReason.unreadable => ChapterIssueKind.empty,
    ChapterIssueReason.errorPage => ChapterIssueKind.errorPage,
    ChapterIssueReason.html ||
    ChapterIssueReason.replacements => ChapterIssueKind.garbled,
    ChapterIssueReason.tooShort => ChapterIssueKind.tooShort,
  };
}

final class ChapterHealthReport {
  const ChapterHealthReport({
    required this.totalChapters,
    required this.scannedChapters,
    required this.missingOffline,
    required this.issues,
  });

  final int totalChapters;
  final int scannedChapters;
  final int missingOffline;
  final List<ChapterHealthIssue> issues;

  int get healthyChapters =>
      (scannedChapters - issues.length).clamp(0, scannedChapters);

  bool get isHealthy => issues.isEmpty;

  List<ChapterHealthRepair> get repairs => [
    for (final issue in issues)
      if (issue.repairToken case final token?
          when issue.canRepair && token.isNotEmpty)
        (index: issue.index, token: token),
  ];
}
