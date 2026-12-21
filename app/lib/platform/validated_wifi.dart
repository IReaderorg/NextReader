import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool get supportsValidatedWifi =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// The Android host excludes VPNs, cellular and unvalidated Wi-Fi networks.
Future<bool> onValidatedWifi() async {
  if (!supportsValidatedWifi) return false;
  try {
    const channel = MethodChannel('dev.nextreader.app/tracking');
    return await channel.invokeMethod<bool>('wifiConnected') == true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
