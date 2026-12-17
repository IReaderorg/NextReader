import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:url_launcher/url_launcher.dart';

import '../domain/tracking.dart';
import 'loopback_stub.dart' if (dart.library.io) 'loopback_io.dart';
import 'tracker_http.dart';

typedef BrowserOpen = Future<bool> Function(Uri);
typedef BrowserCallback = Future<Uri> Function(
  Uri url,
  BrowserOpen open,
  Future<void> stopped,
);

Future<bool> _external(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

final class TrackerAuthorization implements SignIn {
  TrackerAuthorization({
    this.open = _external,
    this.callback = listenForAuthorization,
    this.http = const TrackerHttp(),
  });
  final BrowserOpen open;
  final BrowserCallback callback;
  final TrackerHttp http;
  Completer<void>? _cancelled;

  @override
  void cancel() {
    _cancelled?.complete();
    _cancelled = null;
  }

  @override
  String redirect(Tracker tracker) => switch (tracker) {
    Tracker.aniList => 'https://anilist.co/api/v2/oauth/pin',
    Tracker.myAnimeList => MalGrant.redirect.toString(),
    _ => throw TrackIssue.rejected,
  };

  @override
  Future<void> register(Tracker tracker) async {
    final url = switch (tracker) {
      Tracker.aniList => Uri.https('anilist.co', '/settings/developer'),
      Tracker.myAnimeList => Uri.https('myanimelist.net', '/apiconfig'),
      _ => throw TrackIssue.rejected,
    };
    if (!await open(url)) throw TrackIssue.unavailable;
  }

  @override
  Future<String?> authorize(Tracker tracker, String clientId) async {
    cancel();
    if (tracker == Tracker.aniList) {
      if (!RegExp(r'^[0-9]{1,16}$').hasMatch(clientId)) {
        throw TrackIssue.rejected;
      }
      final url = Uri.https('anilist.co', '/api/v2/oauth/authorize', {
        'client_id': clientId,
        'response_type': 'token',
      });
      if (!await open(url)) throw TrackIssue.unavailable;
      return null;
    }
    if (tracker != Tracker.myAnimeList) throw TrackIssue.rejected;
    final grant = MalGrant.create(clientId);
    final stopped = _cancelled = Completer<void>();
    try {
      final result = await callback(grant.url, open, stopped.future);
      if (stopped.isCompleted) throw TrackIssue.stale;
      final token = await grant.exchange(http, result);
      if (stopped.isCompleted) throw TrackIssue.stale;
      return token;
    } on TrackIssue {
      rethrow;
    } on Exception {
      throw TrackIssue.unavailable;
    } finally {
      if (identical(_cancelled, stopped)) _cancelled = null;
    }
  }
}

/// MyAnimeList supports only the plain PKCE method. The verifier stays in
/// memory until this one-time code exchange, and is never persisted.
final class MalGrant {
  MalGrant._(this._clientId, this._state, this._verifier);
  static final redirect = Uri.http('127.0.0.1:48652', '/nextreader/mal');
  final String _clientId;
  final String _state;
  final String _verifier;
  bool _used = false;

  factory MalGrant.create(String clientId) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(clientId)) {
      throw TrackIssue.rejected;
    }
    final random = Random.secure();
    String nonce() =>
        base64UrlEncode(List.generate(48, (_) => random.nextInt(256)));
    return MalGrant._(clientId, nonce(), nonce());
  }

  Uri get url => Uri.https('myanimelist.net', '/v1/oauth2/authorize', {
    'response_type': 'code',
    'client_id': _clientId,
    'state': _state,
    'code_challenge': _verifier,
    'code_challenge_method': 'plain',
    'redirect_uri': redirect.toString(),
  });

  Future<String> exchange(TrackerHttp http, Uri callback) async {
    final params = callback.queryParametersAll;
    final code = callback.queryParameters['code'];
    if (_used ||
        callback.scheme != redirect.scheme ||
        callback.host != redirect.host ||
        callback.port != redirect.port ||
        callback.userInfo.isNotEmpty ||
        callback.path != redirect.path ||
        callback.hasFragment ||
        params.containsKey('error') ||
        params['state']?.length != 1 ||
        params['state']?.first != _state ||
        params['code']?.length != 1 ||
        code == null ||
        !validToken(code)) {
      throw TrackIssue.credentials;
    }
    _used = true;
    final result = await http.request(
      'POST',
      Uri.https('myanimelist.net', '/v1/oauth2/token'),
      form: {
        'client_id': _clientId,
        'code': code,
        'code_verifier': _verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirect.toString(),
      },
    );
    final token = result['access_token'];
    if (token is! String || !validToken(token)) throw TrackIssue.credentials;
    return token;
  }
}
