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
import 'platform/server_preferences.dart';

Future<void> main([List<String> arguments = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (arguments.isNotEmpty) deepLinkChannel.captureWindowLaunch(arguments);
  configureServerPreferences();
  // Start independent local reads together. The privacy gate alone decides
  // when to show content, after checking capture protection and lock state.
  final readPreferences = SharedPreferences.getInstance();
  final security = createSecurity()..prepare();
  final preferences = await readPreferences;
  final services = AppServices.create(
    preferences: preferences,
    plugins: PluginController(EnginePluginStore()),
    openBookWebView: kIsWeb
        ? webBookSnapshot(EngineBookPage(plain: true))
        : defaultTargetPlatform == TargetPlatform.android
        ? androidBookSnapshot(EngineBookPage(plain: false))
        : null,
  );
  runApp(
    NextReader(
      library: createLibrary(),
      backdrop: EngineReaderBackdropStore(),
      security: security,
      preferences: preferences,
      storage: createStorage(preferences),
      services: services,
    ),
  );
}
