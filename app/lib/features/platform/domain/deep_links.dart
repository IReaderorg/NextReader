// Pure-Dart OS Deep Link & Web multi-window URL parser for Omnira.
// Supports `omnira://` custom URL schemes and `/?book=...` web URLs.

enum DeepLinkKind {
  book,
  reader,
  tts,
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

  static List<String> buildWindowArguments({
    required int bookId,
    int? chapter,
  }) {
    _checkTarget(bookId, chapter);
    return [
      '--book',
      '$bookId',
      if (chapter != null) ...['--chapter', '$chapter'],
    ];
  }

  static const _maxIndex = 0xffffffff;

  static void _checkTarget(int bookId, int? chapter) {
    RangeError.checkValueInInterval(bookId, 1, _maxIndex);
    if (chapter != null) RangeError.checkValueInInterval(chapter, 0, _maxIndex);
  }

  /// Match only the desktop book opener's exact argument forms. Reject the
  /// entire request on a malformed chapter or additional launch switches.
  static AppDeepLink? parseWindowArguments(List<String> args) {
    if (args.length != 2 && args.length != 4) return null;
    if (args.first != '--book') return null;
    if (args.length == 4 && args[2] != '--chapter') return null;
    final link = _destination(args[1], args.length == 4 ? args[3] : null);
    return link.isValid && link.bookId! <= _maxIndex ? link : null;
  }

  // Keep decimal values exact on web and native. The shelf reports a
  // missing book for an oversized incoming ID before any native lookup.
  static int? _decimal(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 16) return null;
    final value = int.tryParse(raw, radix: 10);
    if (value == null ||
        value < 0 ||
        value > 0x1fffffffffffff ||
        '$value' != raw) {
      return null;
    }
    return value;
  }

  static AppDeepLink _destination(String? rawId, String? rawChapter) {
    const invalid = AppDeepLink(kind: DeepLinkKind.unknown);
    final book = _decimal(rawId);
    if (book == null || book == 0) return invalid;
    if (rawChapter == null) {
      return AppDeepLink(kind: DeepLinkKind.book, bookId: book);
    }
    final chapter = _decimal(rawChapter);
    if (chapter == null || chapter > _maxIndex) return invalid;
    return AppDeepLink(
      kind: DeepLinkKind.reader,
      bookId: book,
      chapterIndex: chapter,
    );
  }

  /// Parses `omnira://...` deep links or web query URLs (`/?book=2&chapter=0`).
  static AppDeepLink parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const AppDeepLink(kind: DeepLinkKind.unknown);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return const AppDeepLink(kind: DeepLinkKind.unknown);
    }

    if (uri.scheme == 'omnira') {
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
        final ids = [...segments, ...?uri.queryParametersAll['id']];
        return _destination(ids.singleOrNull, null);
      case 'reader':
        final ids = [
          if (segments.isNotEmpty) segments.first,
          ...?uri.queryParametersAll['book'],
        ];
        final chapters = [
          ...segments.skip(1),
          ...?uri.queryParametersAll['chapter'],
        ];
        if (chapters.length > 1) {
          return const AppDeepLink(kind: DeepLinkKind.unknown);
        }
        return _destination(ids.singleOrNull, chapters.firstOrNull ?? '0');
      case 'tts':
        final ids = [
          if (segments.isNotEmpty) segments.first,
          ...?uri.queryParametersAll['book'],
        ];
        final chapters = [
          ...segments.skip(1),
          ...?uri.queryParametersAll['chapter'],
        ];
        if (ids.isEmpty && chapters.isEmpty) {
          return const AppDeepLink(kind: DeepLinkKind.tts);
        }
        if (ids.length != 1 || chapters.length > 1) {
          return const AppDeepLink(kind: DeepLinkKind.unknown);
        }
        final target = _destination(ids.single, chapters.firstOrNull ?? '0');
        if (!target.isValid) return target;
        return AppDeepLink(
          kind: DeepLinkKind.tts,
          bookId: target.bookId,
          chapterIndex: target.chapterIndex,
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
    final all = uri.queryParametersAll;
    if ((all['chapter']?.length ?? 0) > 1) {
      return const AppDeepLink(kind: DeepLinkKind.unknown);
    }
    return _destination(all['book']?.singleOrNull, params['chapter']);
  }

  /// Builds a multi-window web URL pointing at a specific book/chapter.
  static Uri buildWebWindowUri(Uri base, {required int bookId, int? chapter}) {
    _checkTarget(bookId, chapter);
    final query = <String, String>{
      'book': '$bookId',
      if (chapter != null) 'chapter': '$chapter',
    };
    return base.removeFragment().replace(queryParameters: query);
  }
}
