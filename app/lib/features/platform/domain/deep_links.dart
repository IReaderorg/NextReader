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
    required this.raw,
    this.bookId,
    this.chapterIndex,
    this.oauthProvider,
    this.oauthCode,
    this.oauthState,
    this.oauthError,
    this.repoUrl,
  });

  final DeepLinkKind kind;
  final String raw;
  final int? bookId;
  final int? chapterIndex;
  final String? oauthProvider;
  final String? oauthCode;
  final String? oauthState;
  final String? oauthError;
  final Uri? repoUrl;

  bool get isValid => kind != DeepLinkKind.unknown;

  String get summary => switch (kind) {
    DeepLinkKind.book => 'Open book #$bookId',
    DeepLinkKind.reader =>
      'Open book #$bookId · chapter ${(chapterIndex ?? 0) + 1}',
    DeepLinkKind.oauthCallback =>
      oauthError != null
          ? 'OAuth error ($oauthProvider): $oauthError'
          : 'OAuth callback for ${oauthProvider ?? 'provider'}',
    DeepLinkKind.addRepository => 'Add repository: ${repoUrl ?? ''}',
    DeepLinkKind.settings => 'Open Settings',
    DeepLinkKind.community => 'Open Community Hub',
    DeepLinkKind.unknown => 'Unsupported link',
  };

  /// Parses `nextreader://...` deep links or web query URLs (`/?book=2&chapter=0`).
  static AppDeepLink parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return AppDeepLink(kind: DeepLinkKind.unknown, raw: trimmed);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return AppDeepLink(kind: DeepLinkKind.unknown, raw: trimmed);
    }

    if (uri.scheme == 'nextreader') {
      return _parseCustomScheme(uri, trimmed);
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return _parseWebQuery(uri, trimmed);
    }
    return AppDeepLink(kind: DeepLinkKind.unknown, raw: trimmed);
  }

  static AppDeepLink _parseCustomScheme(Uri uri, String raw) {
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
          return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
        }
        return AppDeepLink(kind: DeepLinkKind.book, raw: raw, bookId: id);
      case 'reader':
        final id = segments.isNotEmpty
            ? int.tryParse(segments.first)
            : int.tryParse(uri.queryParameters['book'] ?? '');
        final chapter = segments.length >= 2
            ? int.tryParse(segments[1])
            : int.tryParse(uri.queryParameters['chapter'] ?? '0');
        if (id == null || id <= 0 || chapter == null || chapter < 0) {
          return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
        }
        return AppDeepLink(
          kind: DeepLinkKind.reader,
          raw: raw,
          bookId: id,
          chapterIndex: chapter,
        );
      case 'oauth':
        final provider =
            uri.queryParameters['provider'] ??
            (segments.length >= 2 ? segments[1] : 'tracker');
        final code = uri.queryParameters['code'];
        final state = uri.queryParameters['state'];
        final error = uri.queryParameters['error'];
        if ((code == null || code.isEmpty) &&
            (error == null || error.isEmpty)) {
          return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
        }
        return AppDeepLink(
          kind: DeepLinkKind.oauthCallback,
          raw: raw,
          oauthProvider: provider,
          oauthCode: code,
          oauthState: state,
          oauthError: error,
        );
      case 'source':
        final repoRaw = uri.queryParameters['repo']?.trim() ?? '';
        final repoUri = Uri.tryParse(repoRaw);
        if (repoUri == null ||
            repoUri.scheme != 'https' ||
            repoUri.host.isEmpty ||
            repoUri.userInfo.isNotEmpty) {
          return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
        }
        return AppDeepLink(
          kind: DeepLinkKind.addRepository,
          raw: raw,
          repoUrl: repoUri,
        );
      case 'settings':
        return AppDeepLink(kind: DeepLinkKind.settings, raw: raw);
      case 'community':
        return AppDeepLink(kind: DeepLinkKind.community, raw: raw);
      default:
        return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
    }
  }

  static AppDeepLink _parseWebQuery(Uri uri, String raw) {
    final params = uri.queryParameters;
    final bookId = int.tryParse(params['book'] ?? '');
    if (bookId != null && bookId > 0) {
      final chapter = int.tryParse(params['chapter'] ?? '');
      if (chapter != null && chapter >= 0) {
        return AppDeepLink(
          kind: DeepLinkKind.reader,
          raw: raw,
          bookId: bookId,
          chapterIndex: chapter,
        );
      }
      return AppDeepLink(kind: DeepLinkKind.book, raw: raw, bookId: bookId);
    }
    if (params.containsKey('oauth') &&
        ((params['code']?.isNotEmpty ?? false) ||
            (params['error']?.isNotEmpty ?? false))) {
      return AppDeepLink(
        kind: DeepLinkKind.oauthCallback,
        raw: raw,
        oauthProvider: params['oauth'],
        oauthCode: params['code'],
        oauthState: params['state'],
        oauthError: params['error'],
      );
    }
    return AppDeepLink(kind: DeepLinkKind.unknown, raw: raw);
  }

  /// Builds a multi-window web URL pointing at a specific book/chapter.
  static Uri buildWebWindowUri(Uri base, {required int bookId, int? chapter}) {
    final query = <String, String>{
      'book': '$bookId',
      if (chapter != null && chapter >= 0) 'chapter': '$chapter',
    };
    return base.replace(queryParameters: query);
  }
}
