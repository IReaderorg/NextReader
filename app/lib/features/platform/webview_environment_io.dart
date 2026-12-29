import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// WebView2 needs a writable profile. Keep the local media renderer separate
/// from the interactive browser and its site sessions.
enum ReaderWebProfile {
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
    // WebView2 ignores InAppWebViewSettings.mediaPlaybackRequiresUserGesture;
    // Flutter playback controls live outside the WebView document, so allow
    // unmuted playback in the dedicated media profile without a DOM gesture.
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(
        userDataFolder: directory,
        additionalBrowserArguments:
            '--autoplay-policy=no-user-gesture-required',
      ),
    );
  }
}

/// One Windows sign-in handoff. Never enter the reusable profile cache.
final class IsolatedWebProfile {
  IsolatedWebProfile._(this._folder, this.environment);

  final Directory _folder;
  final WebViewEnvironment environment;
  Future<void>? _closing;

  static Future<IsolatedWebProfile> open() async {
    // WebView debug callbacks include visited URLs. Disable that logging
    // before any private navigation, including in developer builds.
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
    if (!Platform.isWindows ||
        Platform.environment.containsKey('WEBVIEW2_USER_DATA_FOLDER') ||
        PlatformInAppWebViewController.debugLoggingSettings.enabled) {
      throw UnsupportedError('source.webviewUnavailable');
    }
    final folder = await Directory.systemTemp.createTemp('omnira-session-');
    WebViewEnvironment? environment;
    try {
      environment = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
      );
      // Older runtimes silently ignore the InPrivate controller option.
      if (!await environment.isInterfaceSupported(
        WebViewInterface.ICoreWebView2Environment10,
      )) {
        throw UnsupportedError('source.webviewUnavailable');
      }
      return IsolatedWebProfile._(folder, environment);
    } catch (_) {
      await _discard(folder, environment);
      throw UnsupportedError('source.webviewUnavailable');
    }
  }

  Future<void> dispose() => _closing ??= _discard(_folder, environment);

  static Future<void> _discard(
    Directory folder,
    WebViewEnvironment? environment,
  ) async {
    try {
      await environment?.dispose().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Still remove only the directory this operation created.
    }
    // WebView2 can keep its profile locked briefly after the view closes.
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        await folder.delete(recursive: true);
        return;
      } on FileSystemException {
        if (attempt == 5) return;
        await Future<void>.delayed(Duration(milliseconds: 100 << attempt));
      }
    }
  }
}
