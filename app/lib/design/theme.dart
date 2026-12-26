import 'package:material_ui/material_ui.dart';

part 'reference_palettes.dart';

enum Palette {
  system,
  paper,
  night,
  oled,
  ink,
  gold,
  goldDark,
  sepia,
  midnight,
  greenApple,
  strawberry,
  tako,
  lavender,
  tealTurquoise,
  yotsuba,
  yinYang,
  yinYangDark,
  tidalWave,
  nord,
  catppuccin,
  tachiyomiLight(-1),
  tachiyomiDark(-2),
  blueLight(-3),
  blueDark(-4),
  midnightLight(-5),
  midnightDark(-6),
  greenAppleLight(-7),
  greenAppleDark(-8),
  strawberriesLight(-9),
  strawberriesDark(-10),
  takoLight(-11),
  takoDark(-12),
  oceanBlueLight(-13),
  oceanBlueDark(-14),
  sunsetOrangeLight(-15),
  sunsetOrangeDark(-16),
  lavenderPurpleLight(-17),
  lavenderPurpleDark(-18),
  forestGreenLight(-19),
  forestGreenDark(-20),
  monochromeMinimalLight(-21),
  monochromeMinimalDark(-22),
  cherryBlossomLight(-23),
  cherryBlossomDark(-24),
  midnightSkyLight(-25),
  midnightSkyDark(-26),
  autumnHarvestLight(-27),
  autumnHarvestDark(-28),
  emeraldForestLight(-29),
  emeraldForestDark(-30),
  roseGoldLight(-31),
  roseGoldDark(-32),
  webnovelRoyalLight(-33),
  webnovelRoyalDark(-34),
  crimsonPhoenixLight(-35),
  crimsonPhoenixDark(-36),
  azureCultivatorLight(-37),
  azureCultivatorDark(-38),
  goldenEmpireLight(-39),
  goldenEmpireDark(-40);

  const Palette([this.iReaderId]);

  /// Built-in theme identity in IReader. Existing NextReader presets use names.
  final int? iReaderId;

  static const classics = <Palette>[
    Palette.system,
    Palette.paper,
    Palette.night,
    Palette.oled,
    Palette.ink,
    Palette.gold,
    Palette.goldDark,
    Palette.sepia,
    Palette.midnight,
    Palette.greenApple,
    Palette.strawberry,
    Palette.tako,
    Palette.lavender,
    Palette.tealTurquoise,
    Palette.yotsuba,
    Palette.yinYang,
    Palette.yinYangDark,
    Palette.tidalWave,
    Palette.nord,
    Palette.catppuccin,
  ];

  static const reference = <Palette>[
    Palette.tachiyomiLight,
    Palette.tachiyomiDark,
    Palette.blueLight,
    Palette.blueDark,
    Palette.midnightLight,
    Palette.midnightDark,
    Palette.greenAppleLight,
    Palette.greenAppleDark,
    Palette.strawberriesLight,
    Palette.strawberriesDark,
    Palette.takoLight,
    Palette.takoDark,
    Palette.oceanBlueLight,
    Palette.oceanBlueDark,
    Palette.sunsetOrangeLight,
    Palette.sunsetOrangeDark,
    Palette.lavenderPurpleLight,
    Palette.lavenderPurpleDark,
    Palette.forestGreenLight,
    Palette.forestGreenDark,
    Palette.monochromeMinimalLight,
    Palette.monochromeMinimalDark,
    Palette.cherryBlossomLight,
    Palette.cherryBlossomDark,
    Palette.midnightSkyLight,
    Palette.midnightSkyDark,
    Palette.autumnHarvestLight,
    Palette.autumnHarvestDark,
    Palette.emeraldForestLight,
    Palette.emeraldForestDark,
    Palette.roseGoldLight,
    Palette.roseGoldDark,
    Palette.webnovelRoyalLight,
    Palette.webnovelRoyalDark,
    Palette.crimsonPhoenixLight,
    Palette.crimsonPhoenixDark,
    Palette.azureCultivatorLight,
    Palette.azureCultivatorDark,
    Palette.goldenEmpireLight,
    Palette.goldenEmpireDark,
  ];
}

abstract final class Space {
  static const double xs = 4,
      sm = 8,
      md = 12,
      lg = 16,
      page = 20,
      xl = 24,
      section = 32;
  static const double target = 48, tablet = 600, rail = 760, maxWidth = 1180;
  // IReader uses 8 dp of outer grid padding and 2 dp around each card.
  static const double shelfMargin = 10,
      shelfGap = 4,
      shelfRow = 4,
      compactCoverRatio = 1.5,
      coverRatio = 1 / .70;

  static int gridColumns(double available, int requested) {
    final inner = available - 2 * shelfMargin + shelfGap;
    final maximum = (inner / (96 + shelfGap)).floor().clamp(1, 8);
    final automatic = (inner / 160).floor();
    return (requested == 0 ? automatic : requested).clamp(1, maximum);
  }

  static const BorderRadius book = BorderRadius.all(Radius.circular(4));
  static const EdgeInsets gutter = EdgeInsets.symmetric(horizontal: page);
  static const EdgeInsets sheet = EdgeInsets.fromLTRB(page, sm, page, xl);
  static const BorderRadius card = BorderRadius.all(Radius.circular(22));
  static const BorderRadius control = BorderRadius.all(Radius.circular(14));
  static const BorderRadius pill = BorderRadius.all(Radius.circular(96));
}

/// Material typography and semantic color roles shared by all reader themes.
/// The platform text scaler remains in control of accessibility sizing.
abstract final class ReaderDesign {
  static const _family = 'Roboto';
  static const _arabic = 'NotoNaskhArabic';
  static const _bengali = 'NextReader UI Bengali';
  static const _devanagari = 'NextReader UI Devanagari';
  static const _malayalam = 'NextReader UI Malayalam';
  static const _tamil = 'NextReader UI Tamil';
  static const _sinhala = 'NextReader UI Sinhala';
  static const _thai = 'NextReader UI Thai';
  static const proseFallback = [
    _arabic,
    _bengali,
    _devanagari,
    _malayalam,
    _tamil,
    _sinhala,
    _thai,
  ];
  static const _jp = 'NextReader UI JP';
  static const _kr = 'NextReader UI KR';
  static const _sc = 'NextReader UI SC';
  static const _tc = 'NextReader UI TC';

  /// Resolve only the active label's scripts. JP also carries the arrows
  /// and rating star in English fallback messages. The regional faces
  /// cover catalog text and native language labels only, not book prose.
  static List<String> uiFallback(Locale? locale) =>
      switch ((locale?.languageCode, locale?.countryCode)) {
        ('zh', 'TW') => const [_arabic, _tc, _jp],
        ('zh', _) => const [_arabic, _sc, _jp],
        ('ko', _) => const [_arabic, _kr, _jp],
        ('bn', _) => const [_arabic, _bengali, _jp],
        ('hi', _) => const [_arabic, _devanagari, _jp],
        ('ml', _) => const [_arabic, _malayalam, _tamil, _jp],
        ('si', _) => const [_arabic, _sinhala, _jp],
        ('th', _) => const [_arabic, _thai, _jp],
        _ => const [_arabic, _jp],
      };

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

  /// Resolve text contrast once when the plugin is loaded. Material controls
  /// use both the scaffold background and the elevated surface in one view.
  static ColorScheme pluginColors(ColorScheme scheme) {
    final foreground = _legible(scheme.surface, scheme.onSurface);
    final background = scheme.surfaceContainerLowest;
    return scheme.copyWith(
      onSurface: foreground,
      surfaceContainerLowest: _legible(background, foreground) == foreground
          ? background
          : scheme.surface,
      onSurfaceVariant: _legible(scheme.surface, scheme.onSurfaceVariant),
      onPrimary: _legible(scheme.primary, scheme.onPrimary),
      onPrimaryContainer: _legible(
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      onSecondary: _legible(scheme.secondary, scheme.onSecondary),
      onSecondaryContainer: _legible(
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      onTertiary: _legible(scheme.tertiary, scheme.onTertiary),
      onTertiaryContainer: _legible(
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      onError: _legible(scheme.error, scheme.onError),
      onErrorContainer: _legible(
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      onInverseSurface: _legible(
        scheme.inverseSurface,
        scheme.onInverseSurface,
      ),
    );
  }

  static ThemeData theme(
    Palette choice,
    Brightness platform, {
    ColorScheme? pluginScheme,
    Locale? locale,
    bool trueBlack = false,
    bool disableFeedback = false,
    Color? customPrimary,
    Color? customSecondary,
    Color? customToolbar,
    String appFamily = _family,
    List<int>? systemAccents,
  }) {
    final fontFallback = appFamily == _family
        ? uiFallback(locale)
        : [_family, ...uiFallback(locale)];
    final baseSpec = pluginScheme == null
        ? _paletteSpec(choice, platform)
        : _PaletteSpec.plugin(pluginScheme);
    final reference = pluginScheme == null ? _referencePalettes[choice] : null;
    final ink = pluginScheme == null && choice == Palette.ink;
    final amoled = trueBlack && baseSpec.dark && !ink;
    final brightness = baseSpec.dark ? Brightness.dark : Brightness.light;
    final accents = !ink && systemAccents?.length == 6 ? systemAccents : null;
    final offset = baseSpec.dark ? 3 : 0;
    final primary = accents == null ? customPrimary : Color(accents[offset]);
    final secondary = accents == null
        ? customSecondary
        : Color(accents[offset + 1]);
    final seeded = primary != null && !ink
        ? ColorScheme.fromSeed(seedColor: primary, brightness: brightness)
        : null;
    final secondarySeed = secondary != null && !ink
        ? ColorScheme.fromSeed(seedColor: secondary, brightness: brightness)
        : null;
    final spec = _PaletteSpec(
      dark: baseSpec.dark,
      background: amoled ? Colors.black : baseSpec.background,
      foreground: baseSpec.foreground,
      foregroundMuted: baseSpec.foregroundMuted,
      primary: seeded?.primary ?? baseSpec.primary,
      onPrimary: seeded?.onPrimary ?? baseSpec.onPrimary,
      fill: seeded?.primaryContainer ?? baseSpec.fill,
      onFill: seeded?.onPrimaryContainer ?? baseSpec.onFill,
      surfaceLow: amoled ? const Color(0xff0e0e10) : baseSpec.surfaceLow,
      surfaceContainer: amoled
          ? const Color(0xff161619)
          : baseSpec.surfaceContainer,
      surfaceHigh: amoled ? const Color(0xff1f1f24) : baseSpec.surfaceHigh,
      surfaceHighest: amoled
          ? const Color(0xff2c2c32)
          : baseSpec.surfaceHighest,
    );
    var scheme = pluginScheme;
    if (scheme != null && (amoled || primary != null || secondary != null)) {
      final tertiary = accents == null ? null : Color(accents[offset + 2]);
      scheme = scheme.copyWith(
        surface: amoled ? Colors.black : null,
        surfaceContainerLowest: spec.background,
        surfaceContainerLow: spec.surfaceLow,
        surfaceContainer: spec.surfaceContainer,
        surfaceContainerHigh: spec.surfaceHigh,
        surfaceContainerHighest: spec.surfaceHighest,
        primary: spec.primary,
        onPrimary: spec.onPrimary,
        primaryContainer: spec.fill,
        onPrimaryContainer: spec.onFill,
        secondary: secondarySeed?.primary ?? seeded?.secondary,
        onSecondary: secondarySeed?.onPrimary ?? seeded?.onSecondary,
        secondaryContainer:
            secondarySeed?.primaryContainer ?? seeded?.secondaryContainer,
        onSecondaryContainer:
            secondarySeed?.onPrimaryContainer ?? seeded?.onSecondaryContainer,
        tertiary: tertiary,
        onTertiary: tertiary == null
            ? null
            : _legible(tertiary, scheme.onTertiary),
      );
    }
    scheme ??= ColorScheme.fromSeed(
      seedColor: spec.primary,
      brightness: spec.dark ? Brightness.dark : Brightness.light,
      surface: amoled
          ? Colors.black
          : reference?.surface.base ?? spec.background,
      onSurface: spec.foreground,
      onSurfaceVariant: spec.foregroundMuted,
      primary: spec.primary,
      onPrimary: spec.onPrimary,
      primaryContainer: spec.fill,
      onPrimaryContainer: spec.onFill,
      secondary:
          secondarySeed?.primary ??
          seeded?.secondary ??
          reference?.secondary.base ??
          spec.primary,
      onSecondary:
          secondarySeed?.onPrimary ??
          seeded?.onSecondary ??
          reference?.secondary.onBase ??
          spec.onPrimary,
      secondaryContainer:
          secondarySeed?.primaryContainer ??
          seeded?.secondaryContainer ??
          reference?.secondary.container ??
          spec.fill,
      onSecondaryContainer:
          secondarySeed?.onPrimaryContainer ??
          seeded?.onSecondaryContainer ??
          reference?.secondary.onContainer ??
          spec.onFill,
      tertiary: ink
          ? Colors.black
          : accents != null
          ? Color(accents[offset + 2])
          : reference?.tertiary.base ??
                Color(spec.dark ? 0xff7adc77 : 0xff006e17),
      onTertiary: ink
          ? Colors.white
          : accents != null
          ? (spec.dark ? Colors.black : Colors.white)
          : reference?.tertiary.onBase ??
                Color(spec.dark ? 0xff003907 : 0xffffffff),
      tertiaryContainer: ink
          ? Colors.black
          : reference?.tertiary.container ??
                Color(spec.dark ? 0xff00530d : 0xff95f990),
      onTertiaryContainer: ink
          ? Colors.white
          : reference?.tertiary.onContainer ??
                Color(spec.dark ? 0xff95f990 : 0xff002202),
      surfaceContainerLow: spec.surfaceLow,
      surfaceContainer: spec.surfaceContainer,
      surfaceContainerHigh: spec.surfaceHigh,
      surfaceContainerHighest: spec.surfaceHighest,
      outline: ink
          ? Colors.black
          : reference?.outline ?? Color(spec.dark ? 0xff938f99 : 0xff79747e),
      inverseSurface: reference?.inverseSurface,
      onInverseSurface: reference?.onInverseSurface,
      inversePrimary: reference?.inversePrimary,
      errorContainer: reference?.error.container,
      onErrorContainer: reference?.error.onContainer,
      outlineVariant: ink
          ? Colors.black
          : Color(spec.dark ? 0xff49454f : 0xffcac4d0),
      error: ink
          ? Colors.black
          : reference?.error.base ?? Color(spec.dark ? 0xfff2b8b5 : 0xffb3261e),
      onError: ink
          ? Colors.white
          : reference?.error.onBase ??
                Color(spec.dark ? 0xff601410 : 0xffffffff),
    );
    final toolbar = ink
        ? null
        : customToolbar ?? (amoled ? null : reference?.bars);
    final originalBar = customToolbar == null && reference != null;
    final onToolbar = toolbar == null || originalBar
        ? spec.foreground
        : toolbar.computeLuminance() > 0.179
        ? Colors.black
        : Colors.white;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: appFamily,
      fontFamilyFallback: fontFallback,
    );
    final type = base.textTheme
        .merge(_type)
        .apply(
          fontFamily: appFamily,
          fontFamilyFallback: fontFallback,
          bodyColor: spec.foreground,
          displayColor: spec.foreground,
        );
    return base.copyWith(
      scaffoldBackgroundColor: spec.background,
      textTheme: type,
      appBarTheme: AppBarThemeData(
        backgroundColor: toolbar ?? spec.background,
        foregroundColor: onToolbar,
        actionsIconTheme: toolbar == null
            ? null
            : IconThemeData(color: onToolbar),
        elevation: 0,
        scrolledUnderElevation: ink || toolbar != null ? 0 : 2,
        surfaceTintColor: ink || toolbar != null
            ? Colors.transparent
            : scheme.surfaceTint,
        toolbarHeight: 64,
        centerTitle: false,
        titleTextStyle: type.titleLarge?.copyWith(
          color: onToolbar,
          fontWeight: FontWeight.w500,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: ink || amoled
            ? spec.background
            : scheme.surfaceContainer,
        indicatorColor: scheme.secondaryContainer,
        elevation: 0,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: spec.background,
        indicatorColor: scheme.secondaryContainer,
        useIndicator: true,
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: ink || amoled
            ? spec.background
            : scheme.surfaceContainerLow,
        elevation: ink ? 0 : 1,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh,
        elevation: ink ? 0 : 3,
        shape: const RoundedRectangleBorder(borderRadius: Space.control),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: ink ? spec.background : scheme.surfaceContainerHigh,
        elevation: ink ? 0 : 3,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(28)),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: ink || amoled
            ? spec.background
            : scheme.surfaceContainer,
        modalBackgroundColor: ink || amoled
            ? spec.background
            : scheme.surfaceContainer,
        elevation: 0,
        modalElevation: ink ? 0 : 1,
        showDragHandle: true,
        dragHandleColor: scheme.onSurfaceVariant.withValues(
          alpha: ink ? 1 : .4,
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      listTileTheme: base.listTileTheme.copyWith(
        enableFeedback: !disableFeedback,
        iconColor: scheme.onSurfaceVariant,
        selectedColor: scheme.primary,
        titleTextStyle: type.bodyLarge,
        subtitleTextStyle: type.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(enableFeedback: !disableFeedback),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(enableFeedback: !disableFeedback),
      ),
      floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
        enableFeedback: !disableFeedback,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          enableFeedback: !disableFeedback,
          minimumSize: const Size(0, Space.target),
          padding: const EdgeInsets.symmetric(
            horizontal: Space.xl,
            vertical: Space.md,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          enableFeedback: !disableFeedback,
          minimumSize: const Size(0, Space.target),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          enableFeedback: !disableFeedback,
          minimumSize: const Size.square(Space.target),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: spec.surfaceLow,
        border: OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: ink ? const BorderSide() : BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: Space.control,
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
      ),
      splashFactory: ink ? NoSplash.splashFactory : base.splashFactory,
    );
  }

  /// Whether [choice] resolves to a dark theme under [platform] brightness.
  static bool isDark(Palette choice, Brightness platform) =>
      _paletteSpec(choice, platform).dark;

  /// Surface and accent preview colors used by the Appearance theme chips.
  static ({Color surface, Color primary}) swatch(
    Palette choice,
    Brightness platform,
  ) {
    final spec = _paletteSpec(choice, platform);
    return (surface: spec.background, primary: spec.primary);
  }

  static _PaletteSpec _paletteSpec(Palette choice, Brightness platform) {
    final dark = switch (choice) {
      Palette.night ||
      Palette.oled ||
      Palette.goldDark ||
      Palette.midnight ||
      Palette.tako ||
      Palette.yinYangDark ||
      Palette.tidalWave ||
      Palette.nord ||
      Palette.catppuccin => true,
      Palette.system => platform == Brightness.dark,
      _ => false,
    };
    return switch (choice) {
      Palette.ink => const _PaletteSpec(
        dark: false,
        background: Colors.white,
        foreground: Colors.black,
        foregroundMuted: Colors.black,
        primary: Colors.black,
        onPrimary: Colors.white,
        fill: Colors.black,
        onFill: Colors.white,
        surfaceLow: Colors.white,
        surfaceContainer: Colors.white,
        surfaceHigh: Colors.white,
        surfaceHighest: Colors.white,
      ),
      Palette.gold => const _PaletteSpec(
        dark: false,
        background: Color(0xfffefdf6),
        foreground: Color(0xff1f1b13),
        foregroundMuted: Color(0xff534c3c),
        primary: Color(0xff8a6500),
        onPrimary: Color(0xffffffff),
        fill: Color(0xfff6e7b8),
        onFill: Color(0xff2b1f00),
        surfaceLow: Color(0xfff7f4e9),
        surfaceContainer: Color(0xfff2eedf),
        surfaceHigh: Color(0xffece6d4),
        surfaceHighest: Color(0xffe4dcc8),
      ),
      Palette.goldDark => const _PaletteSpec(
        dark: true,
        background: Color(0xff191711),
        foreground: Color(0xffece6d9),
        foregroundMuted: Color(0xffcfc6b4),
        primary: Color(0xffe5b94e),
        onPrimary: Color(0xff261a00),
        fill: Color(0xff5a4300),
        onFill: Color(0xffffe08d),
        surfaceLow: Color(0xff211f18),
        surfaceContainer: Color(0xff28251d),
        surfaceHigh: Color(0xff332f25),
        surfaceHighest: Color(0xff423d30),
      ),
      Palette.sepia => const _PaletteSpec(
        dark: false,
        background: Color(0xfff4ecd8),
        foreground: Color(0xff2b2118),
        foregroundMuted: Color(0xff5c4b3b),
        primary: Color(0xff7a4b1e),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffead3b5),
        onFill: Color(0xff2c1704),
        surfaceLow: Color(0xffede3cc),
        surfaceContainer: Color(0xffe7dbc1),
        surfaceHigh: Color(0xffdfd1b4),
        surfaceHighest: Color(0xffd6c6a6),
      ),
      Palette.midnight => const _PaletteSpec(
        dark: true,
        background: Color(0xff16151d),
        foreground: Color(0xffeae7f2),
        foregroundMuted: Color(0xffc6c1d6),
        primary: Color(0xffff6ba3),
        onPrimary: Color(0xff3a001b),
        fill: Color(0xff7b0b3e),
        onFill: Color(0xffffd8e6),
        surfaceLow: Color(0xff1e1d27),
        surfaceContainer: Color(0xff252330),
        surfaceHigh: Color(0xff2f2d3d),
        surfaceHighest: Color(0xff3e3b50),
      ),
      Palette.greenApple => const _PaletteSpec(
        dark: false,
        background: Color(0xfff6fbf5),
        foreground: Color(0xff181d18),
        foregroundMuted: Color(0xff444d44),
        primary: Color(0xff146e36),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffb8f0c4),
        onFill: Color(0xff00210c),
        surfaceLow: Color(0xffedf5ec),
        surfaceContainer: Color(0xffe6efe4),
        surfaceHigh: Color(0xffdee9dc),
        surfaceHighest: Color(0xffd4e2d2),
      ),
      Palette.strawberry => const _PaletteSpec(
        dark: false,
        background: Color(0xfffff8f8),
        foreground: Color(0xff22191b),
        foregroundMuted: Color(0xff534346),
        primary: Color(0xffa81c3e),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffffd9df),
        onFill: Color(0xff3f0013),
        surfaceLow: Color(0xfffbeff0),
        surfaceContainer: Color(0xfff5e6e8),
        surfaceHigh: Color(0xffefdce0),
        surfaceHighest: Color(0xffe7d0d5),
      ),
      Palette.tako => const _PaletteSpec(
        dark: true,
        background: Color(0xff21212e),
        foreground: Color(0xffebeaf4),
        foregroundMuted: Color(0xffc4c2d6),
        primary: Color(0xfff3b375),
        onPrimary: Color(0xff2b1700),
        fill: Color(0xff5e3b16),
        onFill: Color(0xffffdcbe),
        surfaceLow: Color(0xff282837),
        surfaceContainer: Color(0xff303042),
        surfaceHigh: Color(0xff3a3a4f),
        surfaceHighest: Color(0xff494962),
      ),
      Palette.lavender => const _PaletteSpec(
        dark: false,
        background: Color(0xfff6f4fa),
        foreground: Color(0xff1c1824),
        foregroundMuted: Color(0xff4e475c),
        primary: Color(0xff5e3f99),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffe6dcfa),
        onFill: Color(0xff24104a),
        surfaceLow: Color(0xffefecf6),
        surfaceContainer: Color(0xffe9e4f2),
        surfaceHigh: Color(0xffe2dcee),
        surfaceHighest: Color(0xffd9d2e8),
      ),
      Palette.tealTurquoise => const _PaletteSpec(
        dark: false,
        background: Color(0xfff3faf9),
        foreground: Color(0xff10201e),
        foregroundMuted: Color(0xff3a5450),
        primary: Color(0xff006b61),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffbfeae4),
        onFill: Color(0xff002723),
        surfaceLow: Color(0xffe9f4f2),
        surfaceContainer: Color(0xffe1eeec),
        surfaceHigh: Color(0xffd8e8e5),
        surfaceHighest: Color(0xffcee1dd),
      ),
      Palette.yotsuba => const _PaletteSpec(
        dark: false,
        background: Color(0xfffdf7f4),
        foreground: Color(0xff241914),
        foregroundMuted: Color(0xff5c473e),
        primary: Color(0xffa63b13),
        onPrimary: Color(0xffffffff),
        fill: Color(0xfffcdfd3),
        onFill: Color(0xff3a1000),
        surfaceLow: Color(0xfff6ede9),
        surfaceContainer: Color(0xfff0e6e0),
        surfaceHigh: Color(0xffe9ddd6),
        surfaceHighest: Color(0xffe1d4cc),
      ),
      Palette.yinYang => const _PaletteSpec(
        dark: false,
        background: Color(0xffffffff),
        foreground: Color(0xff111111),
        foregroundMuted: Color(0xff4a4a4a),
        primary: Color(0xff1f1f1f),
        onPrimary: Color(0xffffffff),
        fill: Color(0xffe6e6e6),
        onFill: Color(0xff111111),
        surfaceLow: Color(0xfff5f5f5),
        surfaceContainer: Color(0xffeeeeee),
        surfaceHigh: Color(0xffe6e6e6),
        surfaceHighest: Color(0xffdcdcdc),
      ),
      Palette.yinYangDark => const _PaletteSpec(
        dark: true,
        background: Color(0xff121212),
        foreground: Color(0xffefefef),
        foregroundMuted: Color(0xffbdbdbd),
        primary: Color(0xffe0e0e0),
        onPrimary: Color(0xff121212),
        fill: Color(0xff3a3a3a),
        onFill: Color(0xffffffff),
        surfaceLow: Color(0xff1c1c1c),
        surfaceContainer: Color(0xff242424),
        surfaceHigh: Color(0xff2e2e2e),
        surfaceHighest: Color(0xff383838),
      ),
      Palette.tidalWave => const _PaletteSpec(
        dark: true,
        background: Color(0xff081826),
        foreground: Color(0xffe3f0fa),
        foregroundMuted: Color(0xffa9c7de),
        primary: Color(0xff66b8f5),
        onPrimary: Color(0xff002642),
        fill: Color(0xff0f4266),
        onFill: Color(0xffd6ecff),
        surfaceLow: Color(0xff0e2233),
        surfaceContainer: Color(0xff142b3f),
        surfaceHigh: Color(0xff1b364e),
        surfaceHighest: Color(0xff24425c),
      ),
      Palette.nord => const _PaletteSpec(
        dark: true,
        background: Color(0xff2e3440),
        foreground: Color(0xffeceff4),
        foregroundMuted: Color(0xffc2cad8),
        primary: Color(0xff88c0d0),
        onPrimary: Color(0xff12232a),
        fill: Color(0xff3b4e61),
        onFill: Color(0xffe5f3f7),
        surfaceLow: Color(0xff353c4a),
        surfaceContainer: Color(0xff3b4252),
        surfaceHigh: Color(0xff434c5e),
        surfaceHighest: Color(0xff4c566a),
      ),
      Palette.catppuccin => const _PaletteSpec(
        dark: true,
        background: Color(0xff1e1e2e),
        foreground: Color(0xffcdd6f4),
        foregroundMuted: Color(0xffa6adc8),
        primary: Color(0xffcba6f7),
        onPrimary: Color(0xff26143d),
        fill: Color(0xff3e3356),
        onFill: Color(0xfff0e6ff),
        surfaceLow: Color(0xff242438),
        surfaceContainer: Color(0xff2a2a40),
        surfaceHigh: Color(0xff313244),
        surfaceHighest: Color(0xff45475a),
      ),
      Palette.oled => const _PaletteSpec(
        dark: true,
        background: Colors.black,
        foreground: Color(0xffe4e2e6),
        foregroundMuted: Color(0xffcac4d0),
        primary: Color(0xffaec6ff),
        onPrimary: Color(0xff002c71),
        fill: Color(0xff00419e),
        onFill: Color(0xffd8e2ff),
        surfaceLow: Color(0xff242428),
        surfaceContainer: Color(0xff2c2c30),
        surfaceHigh: Color(0xff35353a),
        surfaceHighest: Color(0xff49454f),
      ),
      Palette.system || Palette.paper || Palette.night => _PaletteSpec(
        dark: dark,
        background: Color(dark ? 0xff1b1b1e : 0xfffdfbff),
        foreground: Color(dark ? 0xffe4e2e6 : 0xff1b1b1e),
        foregroundMuted: Color(dark ? 0xffcac4d0 : 0xff49454f),
        primary: Color(dark ? 0xffaec6ff : 0xff0057ce),
        onPrimary: Color(dark ? 0xff002c71 : 0xffffffff),
        fill: Color(dark ? 0xff00419e : 0xffd8e2ff),
        onFill: Color(dark ? 0xffd8e2ff : 0xff001947),
        surfaceLow: Color(dark ? 0xff242428 : 0xfff2f0f5),
        surfaceContainer: Color(dark ? 0xff2c2c30 : 0xffeeedf2),
        surfaceHigh: Color(dark ? 0xff35353a : 0xffe9e8ed),
        surfaceHighest: Color(dark ? 0xff49454f : 0xffe7e0ec),
      ),
      _ => _referenceSpec(choice),
    };
  }
}

final class _PaletteSpec {
  factory _PaletteSpec.plugin(ColorScheme scheme) => _PaletteSpec(
    dark: scheme.brightness == Brightness.dark,
    background: scheme.surfaceContainerLowest,
    foreground: scheme.onSurface,
    foregroundMuted: scheme.onSurfaceVariant,
    primary: scheme.primary,
    onPrimary: scheme.onPrimary,
    fill: scheme.primaryContainer,
    onFill: scheme.onPrimaryContainer,
    surfaceLow: scheme.surfaceContainerLow,
    surfaceContainer: scheme.surfaceContainer,
    surfaceHigh: scheme.surfaceContainerHigh,
    surfaceHighest: scheme.surfaceContainerHighest,
  );

  const _PaletteSpec({
    required this.dark,
    required this.background,
    required this.foreground,
    required this.foregroundMuted,
    required this.primary,
    required this.onPrimary,
    required this.fill,
    required this.onFill,
    required this.surfaceLow,
    required this.surfaceContainer,
    required this.surfaceHigh,
    required this.surfaceHighest,
  });
  final bool dark;
  final Color background,
      foreground,
      foregroundMuted,
      primary,
      onPrimary,
      fill,
      onFill,
      surfaceLow,
      surfaceContainer,
      surfaceHigh,
      surfaceHighest;
}
