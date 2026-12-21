import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'text_share.dart' show TextShareResult;

const _channel = MethodChannel('dev.nextreader.app/share');

bool get supported => defaultTargetPlatform == TargetPlatform.android;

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
