import 'dart:async';

import '../../../shared/data/external_browser.dart';
import '../domain/tracking.dart';

/// One browser handoff per connection sheet. Only the opaque attempt ID
/// returns from the engine when it is listening for a browser callback.
final class TrackerAuthorization implements TrackerBrowser {
  TrackerAuthorization(this._service, {this.open = openExternalBrowser});

  final TrackingService _service;
  final Future<bool> Function(Uri) open;
  Object? _current;
  String? _attempt;
  Timer? _timer;
  Completer<void>? _wake;

  @override
  Future<void> register(String address) => _launch(address);

  Future<void> _launch(String address) async {
    try {
      if (!await open(Uri.parse(address))) {
        throw const TrackingFailure(TrackIssue.unavailable, 'browser');
      }
    } on TrackingFailure {
      rethrow;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        TrackingFailure(TrackIssue.unavailable, 'browser', error),
        stack,
      );
    }
  }

  @override
  Future<bool> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) async {
    cancel();
    final current = _current = Object();
    try {
      final grant = await _service.authorize(
        tracker,
        clientId: clientId,
        reply: reply,
      );
      final id = grant.attemptId;
      if (_current != current) {
        if (id != null) unawaited(_release(id));
        return false;
      }
      _attempt = id;
      await _launch(grant.url);
      // A token or PIN flow leaves the editor open for manual input.
      if (id == null) return false;
      while (_current == current) {
        try {
          await _service.finish(id);
          if (_current != current) return false;
          _attempt = null;
          return true;
        } on TrackingFailure catch (failure) {
          if (_current != current) return false;
          if (failure.issue != TrackIssue.pending) rethrow;
          final wake = _wake = Completer<void>();
          _timer = Timer(const Duration(seconds: 1), wake.complete);
          await wake.future;
        }
      }
      return false;
    } on TrackingFailure {
      if (_current != current) return false;
      rethrow;
    } finally {
      if (identical(_current, current)) cancel();
    }
  }

  @override
  void cancel() {
    _current = null;
    _timer?.cancel();
    _timer = null;
    final wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
    final id = _attempt;
    _attempt = null;
    if (id != null) unawaited(_release(id));
  }

  Future<void> _release(String id) async {
    try {
      await _service.cancel(id);
    } on TrackingFailure {
      // The local callback also expires when cancellation cannot be delivered.
    }
  }
}
