/// Both speech and translation send sensitive text to a user-selected server.
/// Accept only the provider root or the exact path. Route HTTP localhost to
/// a literal loopback address, independent of device DNS.
({Uri endpoint, bool local}) trustedEndpoint(String address, String path) {
  final raw = address.trim();
  final uri = Uri.tryParse(raw);
  const invalid = FormatException(
    'Use an HTTPS server or a loopback address, without credentials or a query.',
  );
  if (raw.length > 512 ||
      RegExp(r'[\s@\\%]').hasMatch(raw) ||
      uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port <= 0 ||
      uri.port > 65535 ||
      !{'', '/', path}.contains(uri.path)) {
    throw invalid;
  }
  final local = {'127.0.0.1', 'localhost', '::1'}.contains(uri.host);
  if (uri.scheme != 'https' && !(local && uri.scheme == 'http')) {
    throw invalid;
  }
  return (
    local: local,
    endpoint: uri.replace(
      host: uri.host == 'localhost' && uri.scheme == 'http'
          ? '127.0.0.1'
          : uri.host,
      path: path,
    ),
  );
}
