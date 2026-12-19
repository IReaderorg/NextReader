import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'workbench.dart';

void main() {
  const define = String.fromEnvironment('NEXTREADER_STORY');
  runApp(Playground(initial: Preview.launch(Uri.base, define)));
}
