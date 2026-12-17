import 'dart:async';
import 'dart:io';

import '../domain/tracking.dart';

/// Bind before opening the browser. Never expose a listener on a LAN address.
Future<Uri> listenForAuthorization(
  Uri url,
  Future<bool> Function(Uri) open,
  Future<void> stopped,
) async {
  final target = Uri.parse(url.queryParameters['redirect_uri']!);
  final server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    target.port,
  );
  try {
    Future<Uri> receive() async {
      if (!await open(url)) throw TrackIssue.unavailable;
      await for (final request in server) {
        final callback = request.requestedUri;
        final accepted =
            request.method == 'GET' &&
            callback.origin == target.origin &&
            callback.path == target.path &&
            callback.queryParameters['state'] == url.queryParameters['state'];
        final response = request.response;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.headers.set('Referrer-Policy', 'no-referrer');
        response.headers.contentType = ContentType.text;
        response.statusCode = accepted ? HttpStatus.ok : HttpStatus.badRequest;
        response.write(
          accepted
              ? 'Return to NextReader to finish signing in.'
              : 'Invalid request.',
        );
        await response.close();
        if (accepted) return callback;
      }
      throw TrackIssue.unavailable;
    }

    return await Future.any<Uri>([
      receive(),
      stopped.then<Uri>((_) => throw TrackIssue.stale),
    ]).timeout(const Duration(minutes: 2));
  } finally {
    await server.close(force: true);
  }
}
