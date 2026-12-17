import 'dart:io';

import 'package:local_auth/local_auth.dart';

/// Android uses enrolled biometrics. Windows Hello selects the enrolled
/// verification method. Neither platform returns user credentials to Dart.
final class DeviceAuth {
  const DeviceAuth();
  Future<bool> supported() async {
    final local = LocalAuthentication();
    if (Platform.isWindows) return local.isDeviceSupported();
    if (!Platform.isAndroid) return false;
    return (await local.getAvailableBiometrics()).isNotEmpty;
  }

  Future<bool> authenticate(String reason) async {
    try {
      return await LocalAuthentication().authenticate(
        localizedReason: reason,
        biometricOnly: Platform.isAndroid,
      );
    } on LocalAuthException {
      return false;
    }
  }
}
