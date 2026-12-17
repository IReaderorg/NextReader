import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'features/storage/data/preview_folders.dart'
    if (dart.library.io) 'features/storage/data/native_folders.dart';
import 'preview.dart' if (dart.library.io) 'bridge/native_library.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  runApp(
    NextReader(
      library: createLibrary(),
      preferences: preferences,
      storage: createStorage(preferences),
    ),
  );
}
