import 'package:material_ui/material_ui.dart';

enum Palette { system, paper, night, oled, ink }

abstract final class Space {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double page = 20;
  static const double xl = 24;
  static const double section = 32;
  static const double target = 48;
  static const double rail = 760;
  static const double maxWidth = 1180;
  static const EdgeInsets gutter = EdgeInsets.symmetric(horizontal: page);
  static const EdgeInsets sheet = EdgeInsets.fromLTRB(page, sm, page, xl);
  static const BorderRadius card = BorderRadius.all(Radius.circular(22));
  static const BorderRadius control = BorderRadius.all(Radius.circular(14));
}

abstract final class ReaderDesign {
  static ThemeData theme(Palette choice, Brightness platform) {
    final dark =
        choice == Palette.night ||
        choice == Palette.oled ||
        (choice == Palette.system && platform == Brightness.dark);
    final ink = choice == Palette.ink;
    final canvas = switch (choice) {
      Palette.oled => Colors.black,
      Palette.ink => Colors.white,
      _ => dark ? const Color(0xff111614) : const Color(0xfffaf9f5),
    };
    final foreground = ink
        ? Colors.black
        : Color(dark ? 0xfff6f5ee : 0xff192620);
    final accent = ink ? Colors.black : Color(dark ? 0xff93e5c6 : 0xff126753);
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: dark ? Brightness.dark : Brightness.light,
      surface: canvas,
      onSurface: foreground,
      onSurfaceVariant: ink
          ? Colors.black
          : Color(dark ? 0xffbcc9c4 : 0xff55635e),
      primary: accent,
      onPrimary: dark ? const Color(0xff072b20) : Colors.white,
      primaryContainer: ink
          ? Colors.white
          : Color(dark ? 0xff1c453a : 0xffd8eee5),
      onPrimaryContainer: ink
          ? Colors.black
          : Color(dark ? 0xffc9fae8 : 0xff094435),
      surfaceContainerLow: ink
          ? Colors.white
          : Color(dark ? 0xff1b211e : 0xfff1f2ec),
      outlineVariant: ink
          ? Colors.black
          : Color(dark ? 0xff38433e : 0xffdce2dd),
    );
    final base = ThemeData(colorScheme: scheme);
    final type = base.textTheme.apply(
      bodyColor: foreground,
      displayColor: foreground,
    );
    return base.copyWith(
      scaffoldBackgroundColor: canvas,
      textTheme: type.copyWith(
        headlineLarge: type.headlineLarge?.copyWith(
          fontFamily: 'Lora',
          fontWeight: FontWeight.w600,
          letterSpacing: -1,
        ),
        headlineMedium: type.headlineMedium?.copyWith(
          fontFamily: 'Lora',
          fontWeight: FontWeight.w600,
          letterSpacing: -.8,
        ),
        titleLarge: type.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -.55,
        ),
        titleMedium: type.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -.2,
        ),
        bodyMedium: type.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: canvas,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: canvas,
        indicatorColor: scheme.primaryContainer,
        height: 72,
        elevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: canvas,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, Space.target),
          padding: const EdgeInsets.symmetric(
            horizontal: Space.xl,
            vertical: Space.md,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, Space.target),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        border: const OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: BorderSide.none,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
      ),
      splashFactory: ink ? NoSplash.splashFactory : base.splashFactory,
    );
  }
}
