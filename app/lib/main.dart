import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'app_services.dart';
import 'bridge/native_library.dart';
import 'features/platform/platform_services.dart';
import 'features/plugins/data/engine_plugin_store.dart';
import 'features/plugins/plugin_scope.dart';
import 'features/reader/data/reader_backdrop_store.dart';
import 'features/sources/data/engine_book_page.dart';
import 'features/sources/presentation/android_book_snapshot.dart';
import 'features/sources/presentation/web_book_snapshot.dart';
import 'features/security/preview_security.dart'
    if (dart.library.io) 'features/security/security_services.dart';
import 'features/storage/data/preview_folders.dart'
    if (dart.library.io) 'features/storage/data/native_folders.dart';
import 'platform/native_video_init_stub.dart'
    if (dart.library.io) 'platform/native_video_init_io.dart';
import 'platform/domain/secure_vault.dart' show DesktopProfileUnavailable;
import 'platform/server_preferences.dart';
import 'startup_recovery.dart';

Future<void> main([List<String> arguments = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();
  ensureNativeVideoReady();
  if (arguments.isNotEmpty) deepLinkChannel.captureWindowLaunch(arguments);
  configureServerPreferences();
  final security = createSecurity();
  final reader = await startReader((preferences) {
    final services = AppServices.create(
      preferences: preferences,
      plugins: PluginController(EnginePluginStore()),
      openBookPreview: kIsWeb
          ? webBookSnapshot(EngineBookPage(plain: true))
          : defaultTargetPlatform == TargetPlatform.android
          ? androidBookSnapshot(EngineBookPage(plain: false))
          : null,
    );
    return Omnira(
      library: createLibrary(),
      backdrop: EngineReaderBackdropStore(),
      security: security,
      preferences: preferences,
      storage: createStorage(preferences),
      services: services,
    );
  }, prepareSecurity: security.prepare);
  runApp(reader);
}

Future<Widget> startReader(
  Widget Function(SharedPreferences) open, {
  VoidCallback? prepareSecurity,
}) async {
  // A native Windows retry can follow a different launcher's lease. Read its
  // current lock only after acquiring the library. Other clients can overlap
  // the vault and settings reads as before.
  final desktop = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  if (!desktop) prepareSecurity?.call();
  DesktopProfileUnavailable? unavailable;
  Future<Widget?> load() async {
    unavailable = null;
    final SharedPreferences preferences;
    try {
      preferences = await SharedPreferences.getInstance();
    } on DesktopProfileUnavailable catch (error) {
      unavailable = error;
      return null;
    } catch (_) {
      // Keep the library closed if the settings store is unavailable.
      return null;
    }
    if (desktop) prepareSecurity?.call();
    // Android workers require the current schema. Opening preferences
    // completes the foreground migration, including on a successful retry.
    unawaited(platformNotificationBridge.recoverSchedules());
    return open(preferences);
  }

  return await load() ??
      StartupRecovery(retry: load, profile: () => unavailable);
}
