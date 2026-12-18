import '../domain/source.dart';

/// Cookie harvested from a native WebView challenge (e.g. Cloudflare `cf_clearance`)
/// to merge into a WASM source's isolated Rust cookie jar.
class HarvestedCookie {
  const HarvestedCookie({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.secure = true,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool secure;
}

/// Platform contract for solving CSR/Cloudflare challenges and feeding cookies
/// back into the Rust WASM source host.
abstract interface class WebViewChallengeBridge {
  Future<List<HarvestedCookie>> solveChallenge(Uri url);
}

class UnsupportedWebViewChallengeBridge implements WebViewChallengeBridge {
  const UnsupportedWebViewChallengeBridge();

  @override
  Future<List<HarvestedCookie>> solveChallenge(Uri url) => Future.error(
    const SourceFailure(
      'Open this site in a native WebView to complete verification.',
    ),
  );
}
