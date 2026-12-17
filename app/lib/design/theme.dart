import 'package:material_ui/material_ui.dart';

enum Palette { system, paper, night, oled, ink }

abstract final class Space {
  static const double xs = 4,
      sm = 8,
      md = 12,
      lg = 16,
      page = 20,
      xl = 24,
      section = 32;
  static const double target = 48, rail = 760, maxWidth = 1180;
  static const double shelfMargin = 14,
      shelfGap = 12,
      shelfRow = 14,
      coverRatio = 1 / .70;
  static const BorderRadius book = BorderRadius.all(Radius.circular(4));
  static const EdgeInsets gutter = EdgeInsets.symmetric(horizontal: page);
  static const EdgeInsets sheet = EdgeInsets.fromLTRB(page, sm, page, xl);
  static const BorderRadius card = BorderRadius.all(Radius.circular(22));
  static const BorderRadius control = BorderRadius.all(Radius.circular(14));
  static const BorderRadius pill = BorderRadius.all(Radius.circular(96));
}

/// IReader's AppTypography and the default light/dark Tachiyomi schemes.
/// The platform text scaler remains in control of accessibility sizing.
abstract final class ReaderDesign {
  static const _family = 'Roboto';
  static const TextTheme _type = TextTheme(
    headlineLarge: TextStyle(
      fontSize: 32,
      height: 40 / 32,
      letterSpacing: 0,
      fontWeight: FontWeight.w400,
    ),
    headlineMedium: TextStyle(
      fontSize: 28,
      height: 36 / 28,
      letterSpacing: 0,
      fontWeight: FontWeight.w400,
    ),
    headlineSmall: TextStyle(
      fontSize: 24,
      height: 32 / 24,
      letterSpacing: 0,
      fontWeight: FontWeight.w400,
    ),
    titleLarge: TextStyle(
      fontSize: 22,
      height: 28 / 22,
      letterSpacing: 0,
      fontWeight: FontWeight.w400,
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      height: 24 / 16,
      letterSpacing: .1,
      fontWeight: FontWeight.w500,
    ),
    titleSmall: TextStyle(
      fontSize: 14,
      height: 20 / 14,
      letterSpacing: .1,
      fontWeight: FontWeight.w500,
    ),
    labelLarge: TextStyle(
      fontSize: 14,
      height: 20 / 14,
      letterSpacing: .1,
      fontWeight: FontWeight.w500,
    ),
    labelMedium: TextStyle(
      fontSize: 12,
      height: 16 / 12,
      letterSpacing: .5,
      fontWeight: FontWeight.w500,
    ),
    labelSmall: TextStyle(
      fontSize: 11,
      height: 16 / 11,
      letterSpacing: .5,
      fontWeight: FontWeight.w500,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      height: 24 / 16,
      letterSpacing: .5,
      fontWeight: FontWeight.w400,
    ),
    bodyMedium: TextStyle(
      fontSize: 14,
      height: 20 / 14,
      letterSpacing: .25,
      fontWeight: FontWeight.w400,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      height: 16 / 12,
      letterSpacing: .4,
      fontWeight: FontWeight.w400,
    ),
  );
  static ThemeData theme(Palette choice, Brightness platform) {
    final dark =
        choice == Palette.night ||
        choice == Palette.oled ||
        (choice == Palette.system && platform == Brightness.dark);
    final ink = choice == Palette.ink;
    final background = switch (choice) {
      Palette.oled => Colors.black,
      Palette.ink => Colors.white,
      _ => Color(dark ? 0xff1b1b1e : 0xfffdfbff),
    };
    Color pair(int light, int night, {Color mono = Colors.black}) =>
        ink ? mono : Color(dark ? night : light);
    final primary = pair(0xff0057ce, 0xffaec6ff);
    final onPrimary = pair(0xffffffff, 0xff002c71, mono: Colors.white);
    final fill = pair(0xffd8e2ff, 0xff00419e);
    final onFill = pair(0xff001947, 0xffd8e2ff, mono: Colors.white);
    final foreground = pair(0xff1b1b1e, 0xffe4e2e6);
    final surfaceMuted = pair(0xfff2f0f5, 0xff242428, mono: Colors.white);
    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: dark ? Brightness.dark : Brightness.light,
      surface: background,
      onSurface: foreground,
      onSurfaceVariant: pair(0xff49454f, 0xffcac4d0),
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: fill,
      onPrimaryContainer: onFill,
      secondary: primary,
      onSecondary: onPrimary,
      secondaryContainer: fill,
      onSecondaryContainer: onFill,
      tertiary: pair(0xff006e17, 0xff7adc77),
      onTertiary: pair(0xffffffff, 0xff003907, mono: Colors.white),
      tertiaryContainer: pair(0xff95f990, 0xff00530d),
      onTertiaryContainer: pair(0xff002202, 0xff95f990, mono: Colors.white),
      surfaceContainerLow: surfaceMuted,
      surfaceContainer: pair(0xffeeedf2, 0xff2c2c30, mono: Colors.white),
      surfaceContainerHigh: pair(0xffe9e8ed, 0xff35353a, mono: Colors.white),
      surfaceContainerHighest: pair(0xffe7e0ec, 0xff49454f, mono: Colors.white),
      outline: pair(0xff79747e, 0xff938f99),
      outlineVariant: pair(0xffcac4d0, 0xff49454f),
      error: pair(0xffb3261e, 0xfff2b8b5),
      onError: pair(0xffffffff, 0xff601410, mono: Colors.white),
    );
    final base = ThemeData(colorScheme: scheme, fontFamily: _family);
    final type = base.textTheme
        .merge(_type)
        .apply(
          fontFamily: _family,
          bodyColor: foreground,
          displayColor: foreground,
        );
    return base.copyWith(
      scaffoldBackgroundColor: background,
      textTheme: type,
      appBarTheme: AppBarThemeData(
        backgroundColor: background,
        foregroundColor: foreground,
        scrolledUnderElevation: 0,
        toolbarHeight: 64,
        centerTitle: false,
        titleTextStyle: type.headlineSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: background,
        indicatorColor: fill,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: background,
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
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size.square(Space.target),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: surfaceMuted,
        border: OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: ink ? const BorderSide() : BorderSide.none,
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
