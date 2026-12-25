import 'text_share_native.dart'
    if (dart.library.js_interop) 'text_share_web.dart'
    as platform;

/// A handoff is never evidence that a recipient received the text.
enum TextShareResult { handedOff, cancelled, unavailable }

bool get canShareText => platform.supported;

/// Call synchronously from a visible button press. Never auto-copy on cancel.
Future<TextShareResult> shareText(String text) {
  if (text.trim().isEmpty || text.length > 32768 || !canShareText) {
    return Future.value(TextShareResult.unavailable);
  }
  return platform.send(text);
}
