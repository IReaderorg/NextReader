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

  bool get isActive =>
      status == OperationStatus.running || status == OperationStatus.paused;

  bool get isIndeterminate => completed == null || total == null || total! <= 0;

  Map<String, Object?> toPayload() {
    final max = total != null && total! > 0 ? total! : 0;
    final current = max > 0 ? (completed ?? 0).clamp(0, max) : 0;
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
    };
  }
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
  final _events = StreamController<List<OperationNotice>>.broadcast();

  PlatformAutomationSettings? _cachedSettings;
  DateTime? _settingsLoadedAt;
  bool _permissionAsked = false;

  bool get supported => _port.supported;
  List<OperationNotice> get active => List.unmodifiable(_active.values);
  Stream<List<OperationNotice>> get changes => _events.stream;

  void invalidateSettings() {
    _cachedSettings = null;
    _settingsLoadedAt = null;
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
    try {
      final loaded = await loader();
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

    if (notice.status == OperationStatus.cancelled) {
      _lastSentAt.remove(notice.id);
      _lastSentStatus.remove(notice.id);
      await _port.clear(notice.id);
      return;
    }

    final settings = await _settings(now);
    final quiet = settings.isQuietAt(now.hour, now.minute);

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
        !atBoundary &&
        lastSent != null &&
        now.difference(lastSent) < throttle) {
      return;
    }

    _lastSentAt[notice.id] = now;
    _lastSentStatus[notice.id] = notice.status;
    await _port.show(notice);
  }

  Future<void> clear(String id) async {
    final removed = _active.remove(id) != null;
    _lastSentAt.remove(id);
    _lastSentStatus.remove(id);
    if (removed) _emit();
    if (_port.supported) {
      await _port.clear(id);
    }
  }

  Future<void> clearAll() async {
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
    unawaited(_events.close());
  }
}
