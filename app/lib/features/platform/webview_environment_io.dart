import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// WebView2 needs a writable profile. Keep the local media renderer separate
/// from the interactive browser and its site sessions.
enum ReaderWebProfile {
  challenge('challenge_webview'),
  media('media_webview');

  const ReaderWebProfile(this.folder);
  final String folder;

  static final _profiles = <ReaderWebProfile, Future<WebViewEnvironment>>{};

  Future<WebViewEnvironment?> open() async {
    if (!Platform.isWindows) return null;
    final pending = _profiles.putIfAbsent(this, _create);
    try {
      return await pending;
    } catch (_) {
      _profiles.removeWhere(
        (profile, entry) => profile == this && identical(entry, pending),
      );
      rethrow;
    }
  }

  Future<WebViewEnvironment> _create() async {
    final support = await getApplicationSupportDirectory();
    final directory = path.join(support.path, folder);
    await Directory(directory).create(recursive: true);
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: directory),
    );
  }
}
