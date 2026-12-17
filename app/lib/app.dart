import 'package:material_ui/material_ui.dart';

import 'library.dart';
import 'shelf.dart';

class NextReader extends StatelessWidget {
  const NextReader({super.key, required this.library});

  final Library library;

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xff17624e),
      brightness: brightness,
      surface: Color(dark ? 0xff151917 : 0xfff8f5ee),
      primary: Color(dark ? 0xff99dbc2 : 0xff17624e),
      onSurface: Color(dark ? 0xfff3eee3 : 0xff202522),
    );
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'NextReader',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: Shelf(library: library),
  );
}
