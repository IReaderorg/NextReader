import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/deep_links.dart';
import '../domain/operation_progress.dart';
import '../domain/platform_settings.dart';

final class SharedPreferencesPlatformSettingsStore
    implements PlatformSettingsStore {
  SharedPreferencesPlatformSettingsStore([this._preferences]);

  final SharedPreferences? _preferences;
  static const _key = 'platform.automation.v1';

  @override
  Future<PlatformAutomationSettings> load() async {
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    var settings = const PlatformAutomationSettings();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        settings = PlatformAutomationSettings.fromJson(jsonDecode(raw));
      } on FormatException {
        // The native scheduler still owns its persisted device grant.
      }
    }
    return const PlatformNotificationBridge()._installedSettings(settings);
  }

  @override
  Future<void> save(PlatformAutomationSettings settings) async {
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, jsonEncode(settings.toJson()))) {
      throw StateError('platform.storage');
    }
  }
}

/// Bridges native deep-link intents and Web URL query links
/// into a single broadcast stream of [AppDeepLink] events.
final class PlatformDeepLinkChannel {
  PlatformDeepLinkChannel() {
    if (_mobile) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onDeepLink' && call.arguments is String) {
          dispatchRaw(call.arguments as String);
        }
      });
    }
  }

  static bool get _mobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static const _channel = MethodChannel('dev.omnira.app/deep_links');
  final _controller = StreamController<AppDeepLink>.broadcast();
  AppDeepLink? _windowLaunch;

  Stream<AppDeepLink> get links => _controller.stream;

  /// The runner supplies its arguments before the home route exists. Keep
  /// only the selected destination until onboarding and the privacy gate open.
  void captureWindowLaunch(List<String> arguments) {
    if (kIsWeb ||
        !const {
          TargetPlatform.windows,
          TargetPlatform.linux,
          TargetPlatform.macOS,
        }.contains(defaultTargetPlatform)) {
      return;
    }
    _windowLaunch = AppDeepLink.parseWindowArguments(arguments);
  }

  Future<AppDeepLink?> initialLink() async {
    if (kIsWeb) {
      final parsed = AppDeepLink.parse(Uri.base.toString());
      return parsed.isValid ? parsed : null;
    }
    if (_mobile) {
      try {
        final raw = await _channel.invokeMethod<String>('initialDeepLink');
        if (raw != null && raw.isNotEmpty) {
          final parsed = AppDeepLink.parse(raw);
          return parsed.isValid ? parsed : null;
        }
      } catch (_) {}
    }
    final link = _windowLaunch;
    _windowLaunch = null;
    return link;
  }

  AppDeepLink dispatchRaw(String raw) {
    final parsed = AppDeepLink.parse(raw);
    if (parsed.isValid) {
      _controller.add(parsed);
    }
    return parsed;
  }
}

/// Bridges OS notification preferences and download progress notifications on
/// Android, gracefully no-oping on platforms without Android channels.
final class PlatformNotificationBridge {
  const PlatformNotificationBridge();

  static const _channel = MethodChannel('dev.omnira.app/notifications');
  static final _downloadChanges = StreamController<void>.broadcast();
  static OperationActionHandler? _actions;
  static bool _listening = false;
  static DownloadAlertLabels? _labels;

  void useNotificationLabels(
    DownloadAlertLabels labels, {
    required String pause,
    required String paused,
    required String resume,
    required String cancel,
    required String backup,
    required String createBackup,
    required String updateLibrary,
  }) {
    if (!_android || _labels == labels) return;
    _labels = labels;
    // WorkManager may start without a Flutter engine. Cache generic action
    // labels only, independently of notification and schedule approvals.
    unawaited(
      _workerLabels({
        'pause': pause,
        'paused': paused,
        'resume': resume,
        'cancel': cancel,
        'backup': backup,
        'createBackup': createBackup,
        'updateLibrary': updateLibrary,
      }),
    );
  }

  Future<void> _workerLabels(Map<String, String> labels) async {
    try {
      await _channel.invokeMethod<void>('workerNotificationLabels', labels);
    } on PlatformException {
      // Label storage must not block opening the library.
    } on MissingPluginException {
      // Older Android bridges continue using their existing schedule labels.
    }
  }

  Map<String, String> _alertLabels(DownloadAlertLabels labels) => {
    'channel': labels.channel,
    'running': labels.running,
    'done': labels.done,
    'pause': labels.pause,
    'paused': labels.paused,
    'resume': labels.resume,
    'cancel': labels.cancel,
  };

  Stream<void>? get downloadChanges {
    if (!_android) return null;
    _listen();
    return _downloadChanges.stream;
  }

  void bindOperationActions(OperationActionHandler? handler) {
    if (!supportsOperationNotifications) return;
    _actions = handler;
    _listen();
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onDownloadQueueChanged') {
        _downloadChanges.add(null);
        return true;
      }
      if (call.method != 'onOperationAction') throw MissingPluginException();
      final handler = _actions;
      if (handler == null) return false;
      return switch (call.arguments) {
        {'id': String id, 'controlId': String token, 'action': String action} =>
          await handler(id, token, action),
        _ => false,
      };
    });
  }

  Future<bool> openOsNotificationSettings() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('openNotificationSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool get _windows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  bool get supportsOperationNotifications => _android || _windows;

  Future<bool> _available(String method) async {
    if (!_android) return false;
    try {
      return await _channel.invokeMethod<bool>(method) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> recoverSchedules() => _available('recoverSchedules');

  Future<bool> supportsDownloadScheduling() =>
      _available('supportsDownloadScheduling');

  Future<bool> downloadNotificationsAllowed() =>
      _available('downloadNotificationsAllowed');

  Future<PlatformAutomationSettings> _installedSettings(
    PlatformAutomationSettings editor,
  ) async {
    if (!_android) return editor;
    try {
      final installed = await _channel.invokeMapMethod<String, bool>(
        'downloadPolicy',
      );
      if (installed != null) {
        return PlatformAutomationSettings.fromJson({
          ...editor.toJson(),
          ...installed,
        });
      }
    } on MissingPluginException {
      // A restored editor preference alone is never permission to schedule.
    }
    return editor.copyWith(backgroundSchedulingApproved: false);
  }

  /// The app's preference store remains the editor. Android must separately
  /// acknowledge this installation's opt-in before a worker can run.
  Future<void> applyDownloadSettings(
    PlatformSettingsStore store,
    PlatformAutomationSettings previous,
    PlatformAutomationSettings next, {
    required DownloadAlertLabels labels,
    bool requestPermission = false,
  }) async {
    await store.save(next);
    if (!_android) return;
    try {
      final accepted = await _channel.invokeMethod<bool>(
        'configureBackgroundPolicy',
        {
          ...next.toJson(),
          'grantScheduling':
              next.backgroundDownloadScheduling &&
              next.backgroundSchedulingApproved &&
              !(previous.backgroundDownloadScheduling &&
                  previous.backgroundSchedulingApproved),
          'requestPermission': requestPermission,
          'labels': _alertLabels(labels),
        },
      );
      if (accepted != true) throw StateError('platform.schedule');
    } catch (error, stack) {
      await store.save(previous);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// False explicitly permits the existing foreground path. A missing plugin,
  /// failed enrollment or ambiguous reply cannot bypass the saved policy.
  Future<bool> scheduleDownloadQueue() async {
    if (!_android) return false;
    final labels = _labels;
    final scheduled = await _channel.invokeMethod<bool>(
      'scheduleDownloadQueue',
      labels == null ? null : {'labels': _alertLabels(labels)},
    );
    if (scheduled == null) throw StateError('platform.schedule');
    return scheduled;
  }

  Future<void> requestOperationNotificationPermission() async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<bool>(
        'requestOperationNotificationPermission',
      );
    } catch (_) {}
  }

  Future<void> showOperationNotification(OperationNotice notice) async {
    if (!supportsOperationNotifications) return;
    try {
      await _channel.invokeMethod<void>(
        'showOperationNotification',
        notice.toPayload(),
      );
    } catch (_) {}
  }

  Future<void> clearOperationNotification(String id) async {
    if (!supportsOperationNotifications) return;
    try {
      await _channel.invokeMethod<void>('clearOperationNotification', {
        'id': id,
      });
    } catch (_) {}
  }

  Future<void> clearAllOperationNotifications() async {
    if (!supportsOperationNotifications) return;
    try {
      await _channel.invokeMethod<void>('clearAllOperationNotifications');
    } catch (_) {}
  }
}

final class PlatformOperationNotificationPort
    implements OperationNotificationPort, OperationActionPort {
  const PlatformOperationNotificationPort(this._bridge);

  final PlatformNotificationBridge _bridge;

  @override
  bool get supported => _bridge.supportsOperationNotifications;

  @override
  bool get supportsScheduledDownloads => _bridge._android;

  @override
  void bindActions(OperationActionHandler? handler) =>
      _bridge.bindOperationActions(handler);

  @override
  Future<void> ensurePermission() =>
      _bridge.requestOperationNotificationPermission();

  @override
  Future<void> show(OperationNotice notice) =>
      _bridge.showOperationNotification(notice);

  @override
  Future<void> clear(String id) => _bridge.clearOperationNotification(id);

  @override
  Future<void> clearAll() => _bridge.clearAllOperationNotifications();
}
