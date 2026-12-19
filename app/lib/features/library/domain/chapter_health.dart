enum ChapterIssueKind {
  empty,
  tooShort,
  errorPage,
  garbled;

  String get label => switch (this) {
    ChapterIssueKind.empty => 'Empty',
    ChapterIssueKind.tooShort => 'Too short',
    ChapterIssueKind.errorPage => 'Error page',
    ChapterIssueKind.garbled => 'Garbled text',
  };
}

final class ChapterHealthIssue {
  const ChapterHealthIssue({
    required this.index,
    required this.title,
    required this.kind,
    required this.detail,
    required this.canRepair,
  });

  final int index;
  final String title;
  final ChapterIssueKind kind;
  final String detail;
  final bool canRepair;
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

  List<int> get repairableIndices => [
    for (final issue in issues)
      if (issue.canRepair) issue.index,
  ];

  String formatSummary(String bookTitle) {
    final buffer = StringBuffer()
      ..writeln('Chapter Health Report — $bookTitle')
      ..writeln(
        'Total: $totalChapters | Scanned: $scannedChapters | '
        'Healthy: $healthyChapters | Issues: ${issues.length} | '
        'Not downloaded: $missingOffline',
      );
    for (final issue in issues) {
      buffer.writeln(
        '- #${issue.index + 1} ${issue.title}: ${issue.kind.label} (${issue.detail})',
      );
    }
    return buffer.toString().trimRight();
  }
}
