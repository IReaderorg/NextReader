import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'text_share_result.dart';

const _channel = MethodChannel('dev.omnira.app/share');

bool get supported =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

Future<TextShareResult> send(String text) async {
  try {
    final opened = await _channel.invokeMethod<bool>('shareText', text);
    return opened == true
        ? TextShareResult.handedOff
        : TextShareResult.unavailable;
  } on MissingPluginException {
    return TextShareResult.unavailable;
  } on PlatformException {
    return TextShareResult.unavailable;
  }
}
