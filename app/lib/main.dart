import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'preview.dart' if (dart.library.io) 'bridge/native_library.dart';

void main() {
  runApp(NextReader(library: createLibrary()));
}
