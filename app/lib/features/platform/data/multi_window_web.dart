import 'dart:js_interop';

import '../domain/deep_links.dart';
import '../domain/platform_settings.dart';

@JS('window.open')
external void _openBrowserWindow(String url, String target);

MultiWindowOpener createMultiWindowOpener() => const _WebMultiWindowOpener();

final class _WebMultiWindowOpener implements MultiWindowOpener {
  const _WebMultiWindowOpener();

  @override
  bool get supported => true;

  @override
  Future<bool> openBookWindow({required int bookId, int? chapter}) async {
    final target = AppDeepLink.buildWebWindowUri(
      Uri.base,
      bookId: bookId,
      chapter: chapter,
    );
    _openBrowserWindow(target.toString(), '_blank');
    return true;
  }
}
