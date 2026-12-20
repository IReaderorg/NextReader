import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'app_services.dart';
import 'bridge/native_library.dart';
import 'features/platform/platform_services.dart';
import 'features/security/preview_security.dart'
    if (dart.library.io) 'features/security/security_services.dart';
import 'features/storage/data/preview_folders.dart'
    if (dart.library.io) 'features/storage/data/native_folders.dart';
import 'platform/server_preferences.dart';

Future<void> main([List<String> arguments = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (arguments.isNotEmpty) deepLinkChannel.captureWindowLaunch(arguments);
  configureServerPreferences();
  final preferences = await SharedPreferences.getInstance();
  final services = AppServices.create(preferences: preferences);
  runApp(
    NextReader(
      library: createLibrary(),
      security: createSecurity(),
      preferences: preferences,
      storage: createStorage(preferences),
      services: services,
    ),
  );
}
