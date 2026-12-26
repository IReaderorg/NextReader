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

  static bool _packCode(String code) =>
      code.length == 2 &&
      code != 'en' &&
      code.codeUnits.every((unit) => unit >= 97 && unit <= 122);

  /// Removable ML Kit packs only. Null means the local inventory is unavailable.
  static Future<List<String>?> installedLanguages() async {
    if (!supported) return null;
    try {
      final codes = await _channel.invokeListMethod<String>(
        'installedLanguages',
      );
      if (codes == null || !codes.every(_packCode)) return null;
      return List<String>.unmodifiable(codes);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static Future<DeviceModelState> removeLanguage(
    String language, {
    required bool approved,
  }) async {
    if (!supported || !approved) return DeviceModelState.unavailable;
    if (!_packCode(language)) return DeviceModelState.unsupported;
    try {
      final state = await _channel.invokeMethod<String>('removeLanguage', {
        'language': language,
        'approved': approved,
      });
      return switch (state) {
        'missing' => DeviceModelState.missing,
        'busy' => DeviceModelState.busy,
        'unsupported' => DeviceModelState.unsupported,
        _ => DeviceModelState.unavailable,
      };
    } on PlatformException {
      return DeviceModelState.unavailable;
    } on MissingPluginException {
      return DeviceModelState.unavailable;
    } on TypeError {
      return DeviceModelState.unavailable;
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
