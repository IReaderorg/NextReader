import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/deep_links.dart';
import '../domain/platform_settings.dart';

final class SharedPreferencesPlatformSettingsStore
    implements PlatformSettingsStore {
  static const _key = 'platform.automation.v1';

  @override
  Future<PlatformAutomationSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.trim().isEmpty) {
      return const PlatformAutomationSettings();
    }
    try {
      return PlatformAutomationSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const PlatformAutomationSettings();
    }
  }

  @override
  Future<void> save(PlatformAutomationSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(settings.toJson()));
  }
}

/// Bridges Android/Windows native deep-link intents and Web URL query links
/// into a single broadcast stream of [AppDeepLink] events.
final class PlatformDeepLinkChannel {
  PlatformDeepLinkChannel() {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onDeepLink' && call.arguments is String) {
          dispatchRaw(call.arguments as String);
        }
      });
    }
  }

  static const _channel = MethodChannel('dev.nextreader.app/deep_links');
  final _controller = StreamController<AppDeepLink>.broadcast();

  Stream<AppDeepLink> get links => _controller.stream;

  Future<AppDeepLink?> initialLink() async {
    if (kIsWeb) {
      final parsed = AppDeepLink.parse(Uri.base.toString());
      return parsed.isValid ? parsed : null;
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final raw = await _channel.invokeMethod<String>('initialDeepLink');
        if (raw != null && raw.isNotEmpty) {
          final parsed = AppDeepLink.parse(raw);
          return parsed.isValid ? parsed : null;
        }
      } catch (_) {}
    }
    return null;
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

  static const _channel = MethodChannel('dev.nextreader.app/notifications');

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

  Future<void> syncSchedule(PlatformAutomationSettings settings) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>(
        'configureBackgroundPolicy',
        settings.toJson(),
      );
    } catch (_) {}
  }

  Future<void> reportDownloadProgress({
    required int completed,
    required int total,
    required String title,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('downloadProgress', {
        'completed': completed,
        'total': total,
        'title': title,
      });
    } catch (_) {}
  }
}
