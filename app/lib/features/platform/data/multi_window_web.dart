import 'dart:js_interop';

import '../domain/deep_links.dart';
import '../domain/platform_settings.dart';

@JS('window.open')
external JSObject? _openBrowserWindow(String url, String target);

MultiWindowOpener createMultiWindowOpener() => const _WebMultiWindowOpener();

final class _WebMultiWindowOpener implements MultiWindowOpener {
  const _WebMultiWindowOpener();

  @override
  bool get supported => true;

  @override
  Future<bool> openBookWindow({required int bookId, int? chapter}) async {
    try {
      final target = AppDeepLink.buildWebWindowUri(
        Uri.base,
        bookId: bookId,
        chapter: chapter,
      );
      return _openBrowserWindow(target.toString(), '_blank') != null;
    } catch (_) {
      // Some browser policies throw instead of returning a blocked handle.
      return false;
    }
  }
}
