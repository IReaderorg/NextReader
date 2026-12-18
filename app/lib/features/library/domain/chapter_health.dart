import 'library.dart';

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

final _errorMarkers = [
  '404 not found',
  '502 bad gateway',
  '503 service unavailable',
  '504 gateway timeout',
  'access denied',
  'just a moment...',
  'checking your browser',
  'enable javascript and cookies',
  'cloudflare ray id',
  'attention required! | cloudflare',
];

final _htmlLeakPattern = RegExp(
  r'<\s*(?:!doctype|html|head|body|script|style|div|iframe)\b',
  caseSensitive: false,
);

final _whitespace = RegExp(r'\s+');

/// Inspects a single offline chapter's text for common scraping/import defects
/// matching IReader's Chapter Health checks.
ChapterHealthIssue? inspectChapterText(
  int index,
  String title,
  String text, {
  required bool canRepair,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return ChapterHealthIssue(
      index: index,
      title: title,
      kind: ChapterIssueKind.empty,
      detail: 'Chapter has no readable text',
      canRepair: canRepair,
    );
  }

  final lower = trimmed.toLowerCase();
  if (trimmed.length < 2400) {
    for (final marker in _errorMarkers) {
      if (lower.contains(marker)) {
        return ChapterHealthIssue(
          index: index,
          title: title,
          kind: ChapterIssueKind.errorPage,
          detail: 'Looks like an HTTP or verification error page',
          canRepair: canRepair,
        );
      }
    }
  }

  var replacementChars = 0;
  for (var i = 0; i < trimmed.length; i++) {
    if (trimmed.codeUnitAt(i) == 0xFFFD) replacementChars++;
  }
  if (replacementChars >= 5 && replacementChars * 50 >= trimmed.length) {
    return ChapterHealthIssue(
      index: index,
      title: title,
      kind: ChapterIssueKind.garbled,
      detail: 'Contains $replacementChars corrupted replacement characters',
      canRepair: canRepair,
    );
  }
  if (_htmlLeakPattern.hasMatch(trimmed)) {
    return ChapterHealthIssue(
      index: index,
      title: title,
      kind: ChapterIssueKind.garbled,
      detail: 'Contains unparsed HTML markup',
      canRepair: canRepair,
    );
  }

  final compactLength = trimmed.replaceAll(_whitespace, '').length;
  final words = trimmed.split(_whitespace).where((w) => w.isNotEmpty).length;
  if (compactLength < 60 && words < 20) {
    return ChapterHealthIssue(
      index: index,
      title: title,
      kind: ChapterIssueKind.tooShort,
      detail: '$words words ($compactLength characters)',
      canRepair: canRepair,
    );
  }

  return null;
}

/// Scans all downloaded chapters of a book for empty, short, garbled, or error
/// pages. Un-downloaded chapters are counted without triggering network fetches.
Future<ChapterHealthReport> scanBookHealth({
  required List<ChapterInfo> rows,
  required Set<int> mapped,
  required Future<Chapter> Function(int index) read,
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
}) async {
  final available = [
    for (var i = 0; i < rows.length; i++)
      if (rows[i].available) i,
  ];
  final missingOffline = rows.length - available.length;
  final issues = <ChapterHealthIssue>[];
  var scanned = 0;

  for (final index in available) {
    if (cancelled?.call() == true) break;
    final info = rows[index];
    final canRepair = mapped.contains(index);
    try {
      final chapter = await read(index);
      if (cancelled?.call() == true) break;
      final issue = inspectChapterText(
        index,
        info.title,
        chapter.text,
        canRepair: canRepair,
      );
      if (issue != null) issues.add(issue);
    } catch (_) {
      issues.add(
        ChapterHealthIssue(
          index: index,
          title: info.title,
          kind: ChapterIssueKind.empty,
          detail: 'Could not read offline chapter data',
          canRepair: canRepair,
        ),
      );
    }
    scanned++;
    onProgress?.call(scanned, available.length);
  }

  return ChapterHealthReport(
    totalChapters: rows.length,
    scannedChapters: scanned,
    missingOffline: missingOffline,
    issues: List.unmodifiable(issues),
  );
}
