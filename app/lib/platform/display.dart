import 'package:flutter/services.dart';

/// Serialize window requests on a single channel while leaving each policy
/// (privacy, reading and key navigation) in the feature that owns it.
abstract final class DeviceDisplay {
  static const channel = MethodChannel('dev.nextreader.app/display');
  static Future<bool> secureScreen(bool enabled) =>
      _flag('secureScreen', enabled);
  static Future<bool> keepScreenOn(bool enabled) =>
      _flag('keepScreenOn', enabled);
  static Future<bool> volumeNavigation(bool enabled) =>
      _flag('volumeNavigation', enabled);
  static Future<bool> _flag(String method, bool enabled) async {
    try {
      return await channel.invokeMethod<bool>(method, enabled) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
