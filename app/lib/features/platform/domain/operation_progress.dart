import 'dart:async';

import 'platform_settings.dart';

enum OperationKind {
  download,
  mediaDownload,
  libraryUpdate,
  backup,
  restore,
  bookImport,
  epubExport,
  translation,
  audioCache,
}

enum OperationStatus { running, paused, completed, failed, cancelled }

typedef OperationButton = ({String label, Future<bool> Function() run});
typedef OperationActionHandler = Future<bool> Function(
  String id,
  String controlId,
  String action,
);

/// One set belongs to one operation and phase. Replace it when a checkpoint
/// changes the permitted actions or a different job takes the same slot.
final class OperationControls {
  OperationControls({this.pause, this.resume, this.cancel});

  static int _next = 0;
  final String id = '${DateTime.now().microsecondsSinceEpoch}-${++_next}';
  final OperationButton? pause;
  final OperationButton? resume;
  final OperationButton? cancel;

  Map<String, OperationButton> available(OperationStatus status) => {
    if (status == OperationStatus.running && pause != null) 'pause': pause!,
    if (status == OperationStatus.paused && resume != null) 'resume': resume!,
    if ((status == OperationStatus.running ||
            status == OperationStatus.paused) &&
        cancel != null)
      'cancel': cancel!,
  };
}

/// Privacy-safe progress snapshot for a long-running user operation.
/// Never include book titles, source names, file paths, or private content.
final class OperationNotice {
  const OperationNotice({
    required this.id,
    required this.kind,
    required this.status,
    required this.channel,
    required this.title,
    this.detail,
    this.completed,
    this.total,
    this.notifyOnFinish = true,
    this.controls,
  });

  final String id;
  final OperationKind kind;
  final OperationStatus status;
  final String channel;
  final String title;
  final String? detail;
  final int? completed;
  final int? total;
  final bool notifyOnFinish;
  final OperationControls? controls;

  bool get isActive =>
      status == OperationStatus.running || status == OperationStatus.paused;

  bool get isIndeterminate => completed == null || total == null || total! <= 0;

  Map<String, Object?> toPayload() {
    final max = total != null && total! > 0 ? total! : 0;
    final current = max > 0 ? (completed ?? 0).clamp(0, max) : 0;
    final buttons = controls?.available(status);
    return {
      'id': id,
      'kind': kind.name,
      'status': status.name,
      'channel': channel,
      'title': title,
      'detail': detail,
      'completed': current,
      'total': max,
      'indeterminate': max <= 0,
      'notifyOnFinish': notifyOnFinish,
      if (buttons != null && buttons.isNotEmpty) ...{
        'controlId': controls!.id,
        'actions': buttons.map(
          (action, button) => MapEntry(action, button.label),
        ),
      },
    };
  }
}

abstract interface class OperationActionPort {
  bool get supportsScheduledDownloads;
  void bindActions(OperationActionHandler? handler);
}

abstract interface class OperationNotificationPort {
  bool get supported;
  Future<void> ensurePermission();
  Future<void> show(OperationNotice notice);
  Future<void> clear(String id);
  Future<void> clearAll();
}

/// Coordinates native progress and completion notifications across concurrent
/// long-running operations while enforcing throttling and quiet hours.
final class OperationTracker {
  OperationTracker(
    this._port, {
    this.loadSettings,
    DateTime Function()? clock,
    this.throttle = const Duration(milliseconds: 250),
  }) : _clock = clock ?? DateTime.now;

  final OperationNotificationPort _port;
  final Future<PlatformAutomationSettings> Function()? loadSettings;
  final DateTime Function() _clock;
  final Duration throttle;

  final _active = <String, OperationNotice>{};
  final _lastSentAt = <String, DateTime>{};
  final _lastSentStatus = <String, OperationStatus>{};
  final _publishedControls = <String, String?>{};
  final _reporting = <String, Object>{};
  final _handling = <String>{};
  bool _bound = false;
  final _events = StreamController<List<OperationNotice>>.broadcast();

  PlatformAutomationSettings? _cachedSettings;
  DateTime? _settingsLoadedAt;
  int _settingsGeneration = 0;
  bool _permissionAsked = false;

  bool get supported => _port.supported;
  List<OperationNotice> get active => List.unmodifiable(_active.values);
  Stream<List<OperationNotice>> get changes => _events.stream;

  void invalidateSettings() {
    _settingsGeneration++;
    _cachedSettings = null;
    _settingsLoadedAt = null;
    _publishedControls.clear();
    for (final notice in _active.values.toList()) {
      unawaited(report(notice));
    }
  }

  /// Dispatch only immutable actions still displayed for this task. Recheck
  /// after reading preferences in case a job or a privacy setting changed.
  Future<bool> handleAction(String id, String controlId, String action) async {
    if (_publishedControls[id] != controlId || !_handling.add(id)) return false;
    try {
      final now = _clock();
      final settings = await _settings(now);
      final notice = _active[id];
      final controls = notice?.controls;
      if (notice == null ||
          controls == null ||
          controls.id != controlId ||
          _publishedControls[id] != controlId ||
          !settings.downloadProgressNotifications ||
          settings.isQuietAt(now.hour, now.minute)) {
        return false;
      }
      final button = controls.available(notice.status)[action];
      return button != null && await button.run();
    } catch (_) {
      // A stale or failed job remains available for recovery in its owner.
      return false;
    } finally {
      _handling.remove(id);
    }
  }

  Future<PlatformAutomationSettings> _settings(DateTime now) async {
    final loader = loadSettings;
    if (loader == null) return const PlatformAutomationSettings();
    final loadedAt = _settingsLoadedAt;
    if (_cachedSettings != null &&
        loadedAt != null &&
        now.difference(loadedAt) < const Duration(seconds: 5)) {
      return _cachedSettings!;
    }
    final generation = _settingsGeneration;
    try {
      final loaded = await loader();
      if (generation != _settingsGeneration) return await _settings(now);
      _cachedSettings = loaded;
      _settingsLoadedAt = now;
      return loaded;
    } catch (_) {
      return _cachedSettings ?? const PlatformAutomationSettings();
    }
  }

  void _emit() {
    if (!_events.isClosed) {
      _events.add(List.unmodifiable(_active.values));
    }
  }

  Future<void> report(OperationNotice notice) async {
    final now = _clock();
    final previousStatus = _lastSentStatus[notice.id];
    if (notice.isActive) {
      _active[notice.id] = notice;
    } else {
      _active.remove(notice.id);
    }
    _emit();

    if (!_port.supported) return;
    final event = Object();
    _reporting[notice.id] = event;
    if (!notice.isActive) _publishedControls.remove(notice.id);

    if (notice.status == OperationStatus.cancelled) {
      _reporting.remove(notice.id);
      _lastSentAt.remove(notice.id);
      _lastSentStatus.remove(notice.id);
      await _port.clear(notice.id);
      return;
    }

    final settings = await _settings(now);
    if (_reporting[notice.id] != event) return;
    _reporting.remove(notice.id);
    final quiet = settings.isQuietAt(now.hour, now.minute);
    // The scheduled worker owns an independent, process-restartable
    // notification. A foreground duplicate would issue broader commands
    // and could misreport a worker cancellation as successful completion.
    if (notice.kind == OperationKind.download &&
        settings.backgroundDownloadScheduling &&
        settings.backgroundSchedulingApproved &&
        _port is OperationActionPort &&
        (_port as OperationActionPort).supportsScheduledDownloads) {
      _lastSentAt.remove(notice.id);
      _lastSentStatus.remove(notice.id);
      _publishedControls.remove(notice.id);
      if (previousStatus != null) await _port.clear(notice.id);
      return;
    }

    if (notice.status == OperationStatus.completed ||
        notice.status == OperationStatus.failed) {
      _lastSentAt.remove(notice.id);
      _lastSentStatus.remove(notice.id);
      if (notice.notifyOnFinish &&
          !quiet &&
          settings.downloadCompleteNotifications) {
        await _port.show(notice);
      } else {
        await _port.clear(notice.id);
      }
      return;
    }

    if (quiet || !settings.downloadProgressNotifications) {
      _publishedControls.remove(notice.id);
      if (previousStatus != null) {
        _lastSentAt.remove(notice.id);
        _lastSentStatus.remove(notice.id);
        await _port.clear(notice.id);
      }
      return;
    }

    if (!_permissionAsked) {
      _permissionAsked = true;
      unawaited(_port.ensurePermission());
    }

    final lastSent = _lastSentAt[notice.id];
    final atBoundary =
        notice.total != null &&
        notice.total! > 0 &&
        notice.completed != null &&
        (notice.completed == 0 || notice.completed! >= notice.total!);
    if (previousStatus == notice.status &&
        _publishedControls[notice.id] == notice.controls?.id &&
        !atBoundary &&
        lastSent != null &&
        now.difference(lastSent) < throttle) {
      return;
    }

    _lastSentAt[notice.id] = now;
    _lastSentStatus[notice.id] = notice.status;
    if (!_bound && notice.controls != null && _port is OperationActionPort) {
      (_port as OperationActionPort).bindActions(handleAction);
      _bound = true;
    }
    _publishedControls[notice.id] = notice.controls?.id;
    await _port.show(notice);
  }

  Future<void> clear(String id) async {
    _reporting.remove(id);
    _publishedControls.remove(id);
    final removed = _active.remove(id) != null;
    _lastSentAt.remove(id);
    _lastSentStatus.remove(id);
    if (removed) _emit();
    if (_port.supported) {
      await _port.clear(id);
    }
  }

  Future<void> clearAll() async {
    _reporting.clear();
    _publishedControls.clear();
    final hadAny = _active.isNotEmpty;
    _active.clear();
    _lastSentAt.clear();
    _lastSentStatus.clear();
    if (hadAny) _emit();
    if (_port.supported) {
      await _port.clearAll();
    }
  }

  Future<T> track<T>({
    required String id,
    required OperationKind kind,
    required String channel,
    required String runningTitle,
    required String doneTitle,
    String? failedTitle,
    bool notifyOnFinish = true,
    bool Function(T result)? wasCancelled,
    String? Function(T result)? doneDetail,
    required Future<T> Function(
      void Function({int? completed, int? total, String? detail}) progress,
    )
    run,
  }) async {
    await report(
      OperationNotice(
        id: id,
        kind: kind,
        status: OperationStatus.running,
        channel: channel,
        title: runningTitle,
        notifyOnFinish: notifyOnFinish,
      ),
    );
    try {
      final result = await run(({completed, total, detail}) {
        unawaited(
          report(
            OperationNotice(
              id: id,
              kind: kind,
              status: OperationStatus.running,
              channel: channel,
              title: runningTitle,
              detail: detail,
              completed: completed,
              total: total,
              notifyOnFinish: notifyOnFinish,
            ),
          ),
        );
      });
      if (wasCancelled?.call(result) == true) {
        await report(
          OperationNotice(
            id: id,
            kind: kind,
            status: OperationStatus.cancelled,
            channel: channel,
            title: runningTitle,
            notifyOnFinish: false,
          ),
        );
      } else {
        await report(
          OperationNotice(
            id: id,
            kind: kind,
            status: OperationStatus.completed,
            channel: channel,
            title: doneTitle,
            detail: doneDetail?.call(result),
            notifyOnFinish: notifyOnFinish,
          ),
        );
      }
      return result;
    } catch (_) {
      await report(
        OperationNotice(
          id: id,
          kind: kind,
          status: OperationStatus.failed,
          channel: channel,
          title: failedTitle ?? doneTitle,
          notifyOnFinish: notifyOnFinish,
        ),
      );
      rethrow;
    }
  }

  void dispose() {
    if (_bound) (_port as OperationActionPort).bindActions(null);
    _reporting.clear();
    _publishedControls.clear();
    _active.clear();
    unawaited(_events.close());
  }
}
