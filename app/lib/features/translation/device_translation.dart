import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum DeviceModelState {
  ready,
  missing,
  unsupported,
  unavailable,
  basic,
  busy,
  downloading,
}

/// Thin Android model manager. Chapter data stays on the native worker.
abstract final class DeviceTranslation {
  static const _channel = MethodChannel('dev.nextreader.app/translation');
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> bindWorker() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<bool>('bind');
    } on PlatformException {
      // Only a local task depends on this binding. It fails closed in Rust.
    } on MissingPluginException {
      // A platform without ML Kit may still use configured remote providers.
    }
  }

  static Future<DeviceModelState> models(
    String source,
    String target, {
    bool nano = false,
    bool approvedDownload = false,
  }) async {
    if (!supported) return DeviceModelState.unavailable;
    try {
      final result = await _channel.invokeMethod<String>(
        approvedDownload ? 'download' : 'status',
        {
          'source': source,
          'target': target,
          'approved': approvedDownload,
          'nano': nano,
        },
      );
      return DeviceModelState.values.asNameMap()[result] ??
          DeviceModelState.unavailable;
    } on PlatformException {
      return DeviceModelState.unavailable;
    } on MissingPluginException {
      return DeviceModelState.unavailable;
    }
  }
}
