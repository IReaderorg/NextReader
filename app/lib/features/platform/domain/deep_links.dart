// Pure-Dart OS Deep Link & Web multi-window URL parser for NextReader.
// Supports `nextreader://` custom URL schemes and `/?book=...` web URLs.

enum DeepLinkKind {
  book,
  reader,
  oauthCallback,
  addRepository,
  settings,
  community,
  unknown,
}

final class AppDeepLink {
  const AppDeepLink({
    required this.kind,
    this.bookId,
    this.chapterIndex,
    this.repoUrl,
  });

  final DeepLinkKind kind;
  final int? bookId;
  final int? chapterIndex;
  final Uri? repoUrl;

  bool get isValid => kind != DeepLinkKind.unknown;

  /// Parses `nextreader://...` deep links or web query URLs (`/?book=2&chapter=0`).
  static AppDeepLink parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const AppDeepLink(kind: DeepLinkKind.unknown);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return const AppDeepLink(kind: DeepLinkKind.unknown);
    }

    if (uri.scheme == 'nextreader') {
      return _parseCustomScheme(uri);
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return _parseWebQuery(uri);
    }
    return const AppDeepLink(kind: DeepLinkKind.unknown);
  }

  static bool _isCallback(Map<String, String> params) =>
      (params['code']?.isNotEmpty ?? false) ||
      (params['error']?.isNotEmpty ?? false);

  static AppDeepLink _parseCustomScheme(Uri uri) {
    final host = uri.host.toLowerCase();
    final segments = [
      for (final seg in uri.pathSegments)
        if (seg.isNotEmpty) seg,
    ];
    switch (host) {
      case 'book':
        final id = segments.isNotEmpty
            ? int.tryParse(segments.first)
            : int.tryParse(uri.queryParameters['id'] ?? '');
        if (id == null || id <= 0) {
          return const AppDeepLink(kind: DeepLinkKind.unknown);
        }
        return AppDeepLink(kind: DeepLinkKind.book, bookId: id);
      case 'reader':
        final id = segments.isNotEmpty
            ? int.tryParse(segments.first)
            : int.tryParse(uri.queryParameters['book'] ?? '');
        final chapter = segments.length >= 2
            ? int.tryParse(segments[1])
            : int.tryParse(uri.queryParameters['chapter'] ?? '0');
        if (id == null || id <= 0 || chapter == null || chapter < 0) {
          return const AppDeepLink(kind: DeepLinkKind.unknown);
        }
        return AppDeepLink(
          kind: DeepLinkKind.reader,
          bookId: id,
          chapterIndex: chapter,
        );
      case 'oauth':
        // Recognize legacy callbacks so the shell can explain how to sign in.
        // Never keep the URL, its error fields, or authorization credentials.
        return _isCallback(uri.queryParameters)
            ? const AppDeepLink(kind: DeepLinkKind.oauthCallback)
            : const AppDeepLink(kind: DeepLinkKind.unknown);
      case 'source':
        final repoRaw = uri.queryParameters['repo']?.trim() ?? '';
        final repoUri = Uri.tryParse(repoRaw);
        if (repoUri == null ||
            repoUri.scheme != 'https' ||
            repoUri.host.isEmpty ||
            repoUri.userInfo.isNotEmpty) {
          return const AppDeepLink(kind: DeepLinkKind.unknown);
        }
        return AppDeepLink(kind: DeepLinkKind.addRepository, repoUrl: repoUri);
      case 'settings':
        return const AppDeepLink(kind: DeepLinkKind.settings);
      case 'community':
        return const AppDeepLink(kind: DeepLinkKind.community);
      default:
        return const AppDeepLink(kind: DeepLinkKind.unknown);
    }
  }

  static AppDeepLink _parseWebQuery(Uri uri) {
    final params = uri.queryParameters;
    if (params.containsKey('oauth') && _isCallback(params)) {
      return const AppDeepLink(kind: DeepLinkKind.oauthCallback);
    }
    final bookId = int.tryParse(params['book'] ?? '');
    if (bookId != null && bookId > 0) {
      final chapter = int.tryParse(params['chapter'] ?? '');
      if (chapter != null && chapter >= 0) {
        return AppDeepLink(
          kind: DeepLinkKind.reader,
          bookId: bookId,
          chapterIndex: chapter,
        );
      }
      return AppDeepLink(kind: DeepLinkKind.book, bookId: bookId);
    }
    return const AppDeepLink(kind: DeepLinkKind.unknown);
  }

  /// Builds a multi-window web URL pointing at a specific book/chapter.
  static Uri buildWebWindowUri(Uri base, {required int bookId, int? chapter}) {
    final query = <String, String>{
      'book': '$bookId',
      if (chapter != null && chapter >= 0) 'chapter': '$chapter',
    };
    return base.removeFragment().replace(queryParameters: query);
  }
}
