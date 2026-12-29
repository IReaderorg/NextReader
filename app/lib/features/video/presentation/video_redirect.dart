import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../l10n/app_strings.dart';
import '../../sources/domain/source_video.dart';

typedef ReviewVideoRedirect = Future<bool> Function(
  BuildContext owner,
  bool Function() current,
);

/// Shared by the player and its sheets. The host owns the pending origin
/// and any approval. Never copy a decision to another ticket.
class VideoRedirectReview {
  Object? _request;
  ModalRoute<dynamic>? _dialog;
  Timer? _expiry;

  bool get busy => _request != null;

  // The host expires a pending decision after 90 seconds. A sheet may stop
  // offering it sooner. Only the host can authorize the exact destination.
  static const offerLifetime = Duration(seconds: 90);

  static bool _reviewable(String origin) {
    final uri = Uri.tryParse(origin);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        !origin.contains('%') &&
        uri.origin == origin;
  }

  /// Check only this ticket's pending decision. Never cache an origin or
  /// display the ticket, a signed path or an error returned by the transport.
  static Future<bool> hasPending(PlaybackLease lease) async {
    if (!lease.canReviewRedirect) return false;
    try {
      final origin = await lease.redirectOrigin!();
      return lease.canReviewRedirect && origin != null && _reviewable(origin);
    } catch (_) {
      return false;
    }
  }

  void cancel() {
    _request = null;
    _expiry?.cancel();
    final dialog = _dialog;
    _dialog = null;
    if (dialog != null) _dismiss(dialog);
  }

  void _dismiss(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Null means the original decoder failure needs normal recovery. A
  /// dismissal, stale ticket or failed review must never initiate a fallback.
  Future<bool?> review(
    BuildContext owner,
    PlaybackLease lease, {
    required DateTime? expiresAt,
    required bool Function() current,
    bool explicit = false,
  }) async {
    if (busy || !owner.mounted || lease.closing) return false;
    final lookup = lease.redirectOrigin;
    final decide = lease.redirectDecision;
    if (lookup == null || decide == null) return null;
    final route = ModalRoute.of(owner);
    final request = _request = Object();
    bool active() =>
        identical(request, _request) &&
        owner.mounted &&
        route?.isCurrent == true &&
        !lease.closing &&
        current();
    bool valid() => active() && expiresAt?.isAfter(DateTime.now()) != false;
    try {
      if (!valid()) {
        if (explicit && active()) notify(owner, owner.l10n.videoExpired);
        return false;
      }
      final origin = await lookup();
      if (!owner.mounted || !valid()) return false;
      final s = owner.l10n;
      if (origin == null) {
        if (explicit) notify(owner, s.videoRedirectNone);
        return null;
      }
      if (!_reviewable(origin)) {
        notify(owner, s.videoUnavailable);
        return false;
      }
      // The host already follows approved routes. Only an unknown
      // destination on the current ticket reaches this point.
      if (expiresAt != null) {
        final remaining = expiresAt.difference(DateTime.now());
        // Browser timers have a signed 32-bit millisecond limit. The
        // current-time check above still guards longer leases on every hop.
        if (remaining.inMilliseconds <= 0x7fffffff) {
          _expiry = Timer(remaining, cancel);
        }
      }
      final approved = await confirmReaderAction(
        owner,
        s.videoRedirectReview,
        s.videoRedirectConsent(origin),
        action: s.videoRedirectAllow,
        onRoute: (dialog) {
          if (identical(request, _request)) {
            _dialog = dialog;
          } else {
            _dismiss(dialog);
          }
        },
      );
      if (!identical(request, _request)) return false;
      _dialog = null;
      // Let the owner route and its decoder regain input before checking
      // the selection again. A covered sheet cannot authorize a retry.
      await WidgetsBinding.instance.endOfFrame;
      if (!valid()) return false;
      await decide(origin, approved: approved);
      return approved && valid();
    } catch (_) {
      if (owner.mounted && active()) notify(owner, owner.l10n.videoUnavailable);
      return false;
    } finally {
      if (identical(request, _request)) cancel();
    }
  }
}
