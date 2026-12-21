import 'dart:js_interop';

import 'text_share.dart' show TextShareResult;

@JS('window.isSecureContext')
external bool? get _secure;

@JS('navigator.share')
external JSFunction? get _share;

@JS('navigator')
external _Navigator get _navigator;

extension type _Navigator._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> share(_ShareData data);
}

extension type _ShareData._(JSObject _) implements JSObject {
  external factory _ShareData({required String text});
}

extension type _ErrorName._(JSObject _) implements JSObject {
  external String? get name;
}

bool get supported => _secure == true && _share != null;

Future<TextShareResult> send(String text) async {
  try {
    // Invoke as a navigator method before yielding browser user activation.
    await _navigator.share(_ShareData(text: text)).toDart;
    return TextShareResult.handedOff;
  } catch (error) {
    final cause = error.jsify();
    if (cause != null &&
        cause.isA<JSObject>() &&
        _ErrorName._(cause as JSObject).name == 'AbortError') {
      return TextShareResult.cancelled;
    }
    return TextShareResult.unavailable;
  }
}
