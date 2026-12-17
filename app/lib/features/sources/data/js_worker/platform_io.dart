import 'dart:io';

import 'android_transport.dart';
import 'contract.dart';
import 'platform_stub.dart' as unsupported;
import 'windows_transport.dart';

export 'network.dart' show fetch;

JsTransport createTransport() {
  if (Platform.isAndroid) return AndroidTransport();
  if (Platform.isWindows) return WindowsTransport();
  return unsupported.createTransport();
}
