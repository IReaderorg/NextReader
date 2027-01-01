import 'dart:async';

import '../../../l10n/app_strings.dart';
import '../../platform/domain/operation_progress.dart';
import '../../platform/platform_services.dart' show operationNotifications;
import '../domain/translation_service.dart';
import 'translation_messages.dart';

/// Watches background translation jobs and mirrors their status to the OS
/// notification bar (Android slot `translation`) with Pause / Resume / Cancel
/// controls. Polls only while background jobs are active or paused.
final class TranslationNotificationMonitor {
  TranslationNotificationMonitor({
    required this.service,
    required this.strings,
    required this.allowed,
    OperationTracker? notifications,
    this.pollInterval = const Duration(seconds: 2),
  }) : _notifications = notifications ?? operationNotifications;

  final TranslationService service;
  final AppStrings? Function() strings;
  final bool Function() allowed;
  final OperationTracker _notifications;
  final Duration pollInterval;

  static TranslationNotificationMonitor? _active;

  /// Prompts the active app-level monitor (if mounted) to check the queue.
  static void kick() => _active?.sync();

  Timer? _timer;
  bool _disposed = false;
  bool _polling = false;
  bool _changing = false;
  bool _hadActive = false;
  (bool paused, int done, int total, int count)? _lastReported;

  void attach() {
    _active = this;
    sync();
  }

  void dispose() {
    _disposed = true;
    if (identical(_active, this)) _active = null;
    _timer?.cancel();
    _timer = null;
    _lastReported = null;
    if (_hadActive) {
      _hadActive = false;
      unawaited(_notifications.clear('translation'));
    }
  }

  void sync() {
    if (_disposed || !_notifications.supported) return;
    if (!allowed()) {
      _timer?.cancel();
      _timer = null;
      _lastReported = null;
      if (_hadActive) {
        _hadActive = false;
        unawaited(_notifications.clear('translation'));
      }
      return;
    }
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_disposed || _polling || _changing) return;
    if (!allowed()) {
      _lastReported = null;
      if (_hadActive) {
        _hadActive = false;
        await _notifications.clear('translation');
      }
      return;
    }
    _polling = true;
    try {
      final snapshot = await service.state();
      if (_disposed) return;
      _apply(snapshot);
    } catch (_) {
      // Transient state read failure; keep existing notification until next check.
    } finally {
      _polling = false;
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (_disposed) return;
    _timer = Timer(pollInterval, () {
      if (!_disposed) unawaited(_poll());
    });
  }

  void _apply(TranslationSnapshot snapshot) {
    if (!allowed()) {
      _timer?.cancel();
      if (_hadActive) {
        _hadActive = false;
        unawaited(_notifications.clear('translation'));
      }
      return;
    }
    final s = strings();
    if (s == null) return;
    final background = snapshot.background().toList(growable: false);
    final active = background.where((task) => task.isActive).toList();
    if (active.isNotEmpty) {
      _hadActive = true;
      var done = 0;
      var total = 0;
      for (final task in active) {
        if (task.total > 0) {
          done += task.done;
          total += task.total;
        }
      }
      // Fall back to chapter counts when per-chunk totals aren't ready yet.
      if (total == 0 && background.length > 1) {
        final finished = background
            .where((t) => t.status == TranslationTaskStatus.completed)
            .length;
        done = finished;
        total = background.length;
      }
      final paused = snapshot.paused;
      final reportKey = (paused, done, total, active.length);
      if (_lastReported == reportKey) {
        _schedule();
        return;
      }
      _lastReported = reportKey;
      Future<bool> control(TranslationAction action) async {
        if (_disposed || _changing || !allowed()) return false;
        _changing = true;
        try {
          final next = await service.control(action);
          if (!_disposed) _apply(next);
          return true;
        } catch (_) {
          return false;
        } finally {
          _changing = false;
        }
      }

      unawaited(
        _notifications.report(
          OperationNotice(
            id: 'translation',
            kind: OperationKind.translation,
            status: paused ? OperationStatus.paused : OperationStatus.running,
            channel: s.translation,
            title: s.savedTranslationQueue,
            detail: paused
                ? s.savedTranslationPaused
                : total > 0
                ? s.savedTranslationProgress(done, total)
                : s.savedTranslationPreparing,
            completed: total > 0 ? done : null,
            total: total > 0 ? total : null,
            controls: OperationControls(
              pause: (
                label: s.pause,
                run: () => control(TranslationAction.pause),
              ),
              resume: (
                label: s.resume,
                run: () => control(TranslationAction.resume),
              ),
              cancel: (
                label: s.cancel,
                run: () async {
                  if (_disposed || _changing || !allowed()) return false;
                  _changing = true;
                  try {
                    for (final task in active) {
                      await service.control(
                        TranslationAction.cancel,
                        id: task.id,
                      );
                    }
                    _hadActive = false;
                    _lastReported = null;
                    _timer?.cancel();
                    await _notifications.clear('translation');
                    return true;
                  } catch (_) {
                    return false;
                  } finally {
                    _changing = false;
                  }
                },
              ),
            ),
          ),
        ),
      );
      _schedule();
      return;
    }

    _timer?.cancel();
    _lastReported = null;
    if (!_hadActive) return;
    _hadActive = false;
    final failed = background
        .where((task) => task.status == TranslationTaskStatus.failed)
        .toList();
    final completed = background
        .where((task) => task.status == TranslationTaskStatus.completed)
        .toList();
    if (failed.isNotEmpty) {
      unawaited(
        _notifications.report(
          OperationNotice(
            id: 'translation',
            kind: OperationKind.translation,
            status: OperationStatus.failed,
            channel: s.translation,
            title: s.savedTranslationQueue,
            detail: translationIssueMessage(s, failed.first.issue),
          ),
        ),
      );
    } else if (completed.isNotEmpty) {
      unawaited(
        _notifications.report(
          OperationNotice(
            id: 'translation',
            kind: OperationKind.translation,
            status: OperationStatus.completed,
            channel: s.translation,
            title: s.savedTranslationQueue,
            detail: s.savedTranslationSaved,
          ),
        ),
      );
    } else {
      unawaited(_notifications.clear('translation'));
    }
  }
}
