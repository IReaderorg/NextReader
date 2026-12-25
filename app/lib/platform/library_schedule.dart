import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Only Android stores the grant. A draft can be approved once, after Rust
/// checks the eligible source fingerprints again.
class LibrarySchedule {
  const LibrarySchedule({
    this.enabled = false,
    this.intervalHours = 12,
    this.wifiOnly = true,
    this.charging = false,
    this.completed = 0,
    this.skipEmpty = false,
    this.queueNew = false,
    this.notifications = false,
    this.fingerprint = '',
    this.sourceCount = 0,
  });

  final bool enabled, wifiOnly, charging, skipEmpty, queueNew, notifications;
  final int intervalHours, completed, sourceCount;
  final String fingerprint;
  static const _channel = MethodChannel('dev.nextreader.app/notifications');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static LibrarySchedule _read(Map<String, Object?>? values) {
    if (values == null) throw PlatformException(code: 'unavailable');
    if (values['enabled'] != true) return const LibrarySchedule();
    return LibrarySchedule(
      enabled: true,
      intervalHours: values['intervalHours']! as int,
      wifiOnly: values['wifiOnly']! as bool,
      charging: values['charging']! as bool,
      completed: values['completed']! as int,
      skipEmpty: values['skipEmpty']! as bool,
      queueNew: values['queueNew']! as bool,
      notifications: values['notifications']! as bool,
      sourceCount: values['sourceCount']! as int,
      fingerprint: values['fingerprint'] as String? ?? '',
    );
  }

  static Future<LibrarySchedule> load() async => !supported
      ? const LibrarySchedule()
      : _read(
          await _channel.invokeMapMethod<String, Object?>('librarySchedule'),
        );

  Map<String, Object> get _options => {
    'intervalHours': intervalHours,
    'wifiOnly': wifiOnly,
    'charging': charging,
    'completed': completed,
    'skipEmpty': skipEmpty,
    'queueNew': queueNew,
    'notifications': notifications,
  };

  Future<LibrarySchedule> prepare() async {
    if (!supported) throw PlatformException(code: 'unavailable');
    return _read(
      await _channel.invokeMapMethod<String, Object?>(
        'prepareLibrarySchedule',
        _options,
      ),
    );
  }

  Future<void> save({
    required bool approved,
    String? channelLabel,
    String? doneLabel,
  }) async {
    if (!approved || !enabled || !supported || fingerprint.isEmpty) {
      throw PlatformException(code: 'changed');
    }
    if (notifications &&
        await _channel.invokeMethod<bool>('requestLibraryNotifications') !=
            true) {
      throw PlatformException(code: 'permission');
    }
    await _channel.invokeMethod<void>('saveLibrarySchedule', {
      ..._options,
      'fingerprint': fingerprint,
      'approved': approved,
      'channel': channelLabel,
      'done': doneLabel,
    });
  }

  static Future<void> disable() async {
    if (supported) await _channel.invokeMethod<void>('disableLibrarySchedule');
  }
}
