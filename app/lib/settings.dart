import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';
import 'features/preferences/presentation/reader_controls.dart';
import 'features/reader/display.dart';
import 'features/reader/domain/bilingual.dart';
import 'features/reader/domain/reader_backdrop.dart';
import 'features/reader/domain/reader_options.dart';
import 'features/reader/fonts.dart';

enum ShelfLayout { compact, comfortable, cover, list }

enum RelativeTimeMode { off, short, long }

enum ThumbnailQuality {
  low(128),
  medium(256),
  high(384),
  ultra(512);

  const ThumbnailQuality(this.maxPixels);
  final int maxPixels;
}

final class SavedTheme {
  const SavedTheme({
    required this.name,
    required this.palette,
    this.trueBlackMode = false,
    this.customPrimaryColor,
    this.customSecondaryColor,
    this.readerPaper,
    this.readerInk,
  });

  final String name;
  final Palette palette;
  final bool trueBlackMode;
  final int? customPrimaryColor;
  final int? customSecondaryColor;
  final int? readerPaper;
  final int? readerInk;

  Map<String, Object?> toJson() => {
    'name': name,
    'palette': palette.name,
    'trueBlackMode': trueBlackMode,
    'customPrimaryColor': customPrimaryColor,
    'customSecondaryColor': customSecondaryColor,
    'readerPaper': readerPaper,
    'readerInk': readerInk,
  };

  static int? _parseColor(Object? value) {
    if (value == null) return null;
    if (value is! int || value < 0 || value > 0xFFFFFFFF) return null;
    return 0xFF000000 | (value & 0xFFFFFF);
  }

  static SavedTheme? tryParse(Object? value) {
    if (value is! Map<String, Object?>) return null;
    final rawName = value['name'];
    if (rawName is! String) return null;
    final name = rawName.trim();
    if (name.isEmpty || name.length > 48) return null;
    final paletteName = value['palette'];
    if (paletteName is! String) return null;
    Palette palette;
    try {
      palette = Palette.values.byName(paletteName);
    } catch (_) {
      return null;
    }
    final rawTrueBlack = value['trueBlackMode'];
    if (rawTrueBlack != null && rawTrueBlack is! bool) return null;
    final primaryRaw = value['customPrimaryColor'];
    final secondaryRaw = value['customSecondaryColor'];
    final paperRaw = value['readerPaper'];
    final inkRaw = value['readerInk'];
    final primary = _parseColor(primaryRaw);
    final secondary = _parseColor(secondaryRaw);
    final paper = _parseColor(paperRaw);
    final ink = _parseColor(inkRaw);
    if ((primaryRaw != null && primary == null) ||
        (secondaryRaw != null && secondary == null) ||
        (paperRaw != null && paper == null) ||
        (inkRaw != null && ink == null)) {
      return null;
    }
    return SavedTheme(
      name: name,
      palette: palette,
      trueBlackMode: rawTrueBlack == true,
      customPrimaryColor: primary,
      customSecondaryColor: secondary,
      readerPaper: paper,
      readerInk: ink,
    );
  }
}

class ReadingPreferences extends ChangeNotifier {
  ReadingPreferences(
    this._store, {
    ReaderFontRepository? fontRepository,
    bool restoreFont = true,
    this.backdrop,
  }) {
    final repository =
        fontRepository ?? (_store == null ? null : readerFontRepository);
    fonts = repository == null
        ? null
        : ReaderFonts(
            files: repository,
            record: _store?.get(_fontKey),
            persist: _saveFont,
            changed: () {
              if (hasListeners) notifyListeners();
            },
          );
    if (restoreFont) unawaited(fonts?.restore());
  }

  /// A player can change layout without taking ownership of file selection.
  ReadingPreferences.preview(ReadingPreferences parent)
    : _store = null,
      backdrop = null,
      fonts = parent.fonts {
    bilingualMode = parent.bilingualMode;
    bilingualLayout = parent.bilingualLayout;
    maxPerformanceMode = parent.maxPerformanceMode;
    thumbnailQuality = parent.thumbnailQuality;
    disableHapticFeedback = parent.disableHapticFeedback;
    disableLoadingAnimations = parent.disableLoadingAnimations;
    hideNovelBackdrop = parent.hideNovelBackdrop;
    novelInfoFab = parent.novelInfoFab;
    relativeTime = parent.relativeTime;
    trueBlackMode = parent.trueBlackMode;
    customPrimaryColor = parent.customPrimaryColor;
    customSecondaryColor = parent.customSecondaryColor;
    confirmExit = parent.confirmExit;
    preloadNextChapter = parent.preloadNextChapter;
    showLibraryFab = parent.showLibraryFab;
  }

  static const _fontKey = 'readerFont.v1';
  late final ReaderFonts? fonts;

  Future<void> _saveFont(String? value) async {
    final store = _store;
    if (store == null) return;
    final saved = value == null
        ? await store.remove(_fontKey)
        : await store.setString(_fontKey, value);
    if (!saved) throw StateError('Could not save the selected font.');
  }

  final SharedPreferences? _store;
  final ReaderBackdropStore? backdrop;

  final _sessionViews = <int, String>{};

  String? chapterView(int bookId) {
    final stored = _store?.get('chapterView.v1.$bookId');
    return stored is String ? stored : _sessionViews[bookId];
  }

  Future<void> saveChapterView(int bookId, String value) async {
    final store = _store;
    if (store == null) {
      _sessionViews[bookId] = value;
    } else if (!await store.setString('chapterView.v1.$bookId', value)) {
      throw StateError('Could not save the chapter view.');
    }
  }

  static const _groupHistoryKey = 'groupHistoryByNovel.v1';
  late bool groupHistoryByNovel = _store?.getBool(_groupHistoryKey) ?? false;

  Future<void> saveGroupHistoryByNovel(bool value) async {
    final previous = groupHistoryByNovel;
    groupHistoryByNovel = value;
    notifyListeners();
    try {
      final store = _store;
      if (store != null && !await store.setBool(_groupHistoryKey, value)) {
        throw StateError('Could not save history grouping.');
      }
    } catch (_) {
      if (groupHistoryByNovel == value) {
        groupHistoryByNovel = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  late ShelfLayout browseLayout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.get('browseLayout.v1'),
    orElse: () => ShelfLayout.compact,
  );

  Future<void> saveBrowseLayout(ShelfLayout value) async {
    final store = _store;
    if (store != null &&
        !await store.setString('browseLayout.v1', value.name)) {
      throw StateError('Could not save the browsing layout.');
    }
    browseLayout = value;
    notifyListeners();
  }

  Palette get palette => Palette.values.firstWhere(
    (p) => p.name == _store?.getString('palette'),
    orElse: () => _palette,
  );
  Palette _palette = Palette.system;
  late double size = _store?.getDouble('size') ?? 20;
  late double leading = _store?.getDouble('leading') ?? 1.55;
  static const _readerKey = 'readerOptions.v1';
  late ReaderOptions _readerOptions = ReaderOptions.restore(
    _store?.get(_readerKey),
  );
  ReaderOptions get readerOptions => _readerOptions;
  double get sideMargin =>
      readerOptions.margin?.toDouble() ?? size.clamp(12, 32);
  double get verticalMargin =>
      readerOptions.verticalMargin?.toDouble() ??
      (size * .8).roundToDouble().clamp(8, 24);

  Future<void> saveReaderOptions(ReaderOptions options) async {
    final previous = readerOptions;
    _readerOptions = options;
    notifyListeners();
    try {
      final store = _store;
      if (store != null &&
          !await store.setString(_readerKey, options.encode())) {
        throw StateError('Could not save reading controls.');
      }
    } catch (_) {
      if (identical(_readerOptions, options)) {
        _readerOptions = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  double get paragraphSpace => readerOptions.spacing(size);
  late String languageTag = _store?.getString('languageTag') ?? '';
  late String shelfView = _store?.getString('shelfView.v1') ?? '';
  late bool trackReading = _store?.getBool('trackReading') ?? true;
  late bool showPageNumber = _store?.getBool('showPageNumber') ?? true;
  late bool showCurrentTime = _store?.getBool('showCurrentTime') ?? false;
  late bool keepScreenOn = _store?.getBool('keepScreenOn') ?? false;
  late bool incognito = _store?.getBool('incognito') ?? false;
  late bool serif = _store?.getBool('serif') ?? true;
  late bool bilingualMode = _store?.getBool('bilingualMode') ?? false;
  late BilingualLayout bilingualLayout = BilingualLayout.values.firstWhere(
    (v) => v.name == _store?.getString('bilingualLayout.v1'),
    orElse: () => BilingualLayout.interleaved,
  );
  late bool autoTranslateNext = _store?.getBool('autoTranslateNext') ?? false;
  late bool maxPerformanceMode =
      _store?.getBool('maxPerformanceMode.v1') ?? false;
  late ThumbnailQuality thumbnailQuality = ThumbnailQuality.values.firstWhere(
    (v) => v.name == _store?.getString('thumbnailQuality.v1'),
    orElse: () => ThumbnailQuality.high,
  );
  late bool disableHapticFeedback =
      _store?.getBool('disableHapticFeedback.v1') ?? false;
  late bool disableLoadingAnimations =
      _store?.getBool('disableLoadingAnimations.v1') ?? false;
  late bool hideNovelBackdrop =
      _store?.getBool('hideNovelBackdrop.v1') ?? false;
  late bool novelInfoFab = _store?.getBool('novelInfoFab.v1') ?? true;
  late RelativeTimeMode relativeTime = RelativeTimeMode.values.firstWhere(
    (v) => v.name == _store?.getString('relativeTime.v1'),
    orElse: () => RelativeTimeMode.short,
  );
  late bool trueBlackMode = _store?.getBool('trueBlackMode.v1') ?? false;
  late int? customPrimaryColor = _store?.getInt('customPrimaryColor.v1');
  late int? customSecondaryColor = _store?.getInt('customSecondaryColor.v1');
  late bool confirmExit = _store?.getBool('confirmExit.v1') ?? false;
  late bool preloadNextChapter =
      _store?.getBool('preloadNextChapter.v1') ?? false;
  late bool showLibraryFab = _store?.getBool('showLibraryFab.v1') ?? false;

  bool get reduceMotion => palette == Palette.ink || maxPerformanceMode;
  bool get staticLoading => reduceMotion || disableLoadingAnimations;
  bool get hapticsDisabled => maxPerformanceMode || disableHapticFeedback;
  int coverDecodeBudget(double logicalWidth, double devicePixelRatio) =>
      (logicalWidth * devicePixelRatio).ceil().clamp(
        1,
        thumbnailQuality.maxPixels,
      );

  late ShelfLayout layout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.getString('layout'),
    orElse: () => _store?.getBool('grid') == false
        ? ShelfLayout.list
        : ShelfLayout.compact,
  );
  bool get grid => layout != ShelfLayout.list;
  late int columns = (_store?.getInt('columns') ?? 0).clamp(0, 8);

  Future<void> update({
    Palette? palette,
    String? languageTag,
    String? shelfView,
    double? size,
    double? leading,
    bool? serif,
    bool? trackReading,
    bool? showPageNumber,
    bool? showCurrentTime,
    bool? keepScreenOn,
    bool? incognito,
    bool? bilingualMode,
    BilingualLayout? bilingualLayout,
    bool? autoTranslateNext,
    bool? maxPerformanceMode,
    ThumbnailQuality? thumbnailQuality,
    bool? disableHapticFeedback,
    bool? disableLoadingAnimations,
    bool? hideNovelBackdrop,
    bool? novelInfoFab,
    RelativeTimeMode? relativeTime,
    bool? trueBlackMode,
    int? customPrimaryColor,
    bool clearCustomPrimary = false,
    int? customSecondaryColor,
    bool clearCustomSecondary = false,
    bool? confirmExit,
    bool? preloadNextChapter,
    bool? showLibraryFab,
    bool? grid,
    ShelfLayout? layout,
    int? columns,
  }) async {
    final store = _store;
    final writes = <Future<bool>>[];
    if (shelfView != null) {
      this.shelfView = shelfView;
      if (store != null) writes.add(store.setString('shelfView.v1', shelfView));
    }
    if (languageTag != null) {
      this.languageTag = languageTag;
      if (store != null) {
        writes.add(store.setString('languageTag', languageTag));
      }
    }
    if (palette != null) {
      _palette = palette;
      if (store != null) writes.add(store.setString('palette', palette.name));
    }
    if (size != null) {
      this.size = size;
      if (store != null) writes.add(store.setDouble('size', size));
    }
    if (leading != null) {
      this.leading = leading;
      if (store != null) writes.add(store.setDouble('leading', leading));
    }
    if (trackReading != null) {
      this.trackReading = trackReading;
      if (store != null) {
        writes.add(store.setBool('trackReading', trackReading));
      }
    }
    if (showPageNumber != null) {
      this.showPageNumber = showPageNumber;
      if (store != null) {
        writes.add(store.setBool('showPageNumber', showPageNumber));
      }
    }
    if (showCurrentTime != null) {
      this.showCurrentTime = showCurrentTime;
      if (store != null) {
        writes.add(store.setBool('showCurrentTime', showCurrentTime));
      }
    }
    if (keepScreenOn != null) {
      this.keepScreenOn = keepScreenOn;
      if (store != null) {
        writes.add(store.setBool('keepScreenOn', keepScreenOn));
      }
    }
    if (incognito != null) {
      this.incognito = incognito;
      if (store != null) writes.add(store.setBool('incognito', incognito));
    }
    if (serif != null) {
      this.serif = serif;
      if (store != null) writes.add(store.setBool('serif', serif));
    }
    if (bilingualMode != null) {
      this.bilingualMode = bilingualMode;
      if (store != null) {
        writes.add(store.setBool('bilingualMode', bilingualMode));
      }
    }
    if (bilingualLayout != null) {
      this.bilingualLayout = bilingualLayout;
      if (store != null) {
        writes.add(store.setString('bilingualLayout.v1', bilingualLayout.name));
      }
    }
    if (autoTranslateNext != null) {
      this.autoTranslateNext = autoTranslateNext;
      if (store != null) {
        writes.add(store.setBool('autoTranslateNext', autoTranslateNext));
      }
    }
    if (maxPerformanceMode != null) {
      this.maxPerformanceMode = maxPerformanceMode;
      if (store != null) {
        writes.add(store.setBool('maxPerformanceMode.v1', maxPerformanceMode));
      }
    }
    if (thumbnailQuality != null) {
      this.thumbnailQuality = thumbnailQuality;
      if (store != null) {
        writes.add(
          store.setString('thumbnailQuality.v1', thumbnailQuality.name),
        );
      }
    }
    if (disableHapticFeedback != null) {
      this.disableHapticFeedback = disableHapticFeedback;
      if (store != null) {
        writes.add(
          store.setBool('disableHapticFeedback.v1', disableHapticFeedback),
        );
      }
    }
    if (disableLoadingAnimations != null) {
      this.disableLoadingAnimations = disableLoadingAnimations;
      if (store != null) {
        writes.add(
          store.setBool(
            'disableLoadingAnimations.v1',
            disableLoadingAnimations,
          ),
        );
      }
    }
    if (hideNovelBackdrop != null) {
      this.hideNovelBackdrop = hideNovelBackdrop;
      if (store != null) {
        writes.add(store.setBool('hideNovelBackdrop.v1', hideNovelBackdrop));
      }
    }
    if (novelInfoFab != null) {
      this.novelInfoFab = novelInfoFab;
      if (store != null) {
        writes.add(store.setBool('novelInfoFab.v1', novelInfoFab));
      }
    }
    if (relativeTime != null) {
      this.relativeTime = relativeTime;
      if (store != null) {
        writes.add(store.setString('relativeTime.v1', relativeTime.name));
      }
    }
    if (trueBlackMode != null) {
      this.trueBlackMode = trueBlackMode;
      if (store != null) {
        writes.add(store.setBool('trueBlackMode.v1', trueBlackMode));
      }
    }
    if (clearCustomPrimary) {
      this.customPrimaryColor = null;
      if (store != null) writes.add(store.remove('customPrimaryColor.v1'));
    } else if (customPrimaryColor != null) {
      final normalized = 0xFF000000 | (customPrimaryColor & 0xFFFFFF);
      this.customPrimaryColor = normalized;
      if (store != null) {
        writes.add(store.setInt('customPrimaryColor.v1', normalized));
      }
    }
    if (clearCustomSecondary) {
      this.customSecondaryColor = null;
      if (store != null) writes.add(store.remove('customSecondaryColor.v1'));
    } else if (customSecondaryColor != null) {
      final normalized = 0xFF000000 | (customSecondaryColor & 0xFFFFFF);
      this.customSecondaryColor = normalized;
      if (store != null) {
        writes.add(store.setInt('customSecondaryColor.v1', normalized));
      }
    }
    if (confirmExit != null) {
      this.confirmExit = confirmExit;
      if (store != null) {
        writes.add(store.setBool('confirmExit.v1', confirmExit));
      }
    }
    if (preloadNextChapter != null) {
      this.preloadNextChapter = preloadNextChapter;
      if (store != null) {
        writes.add(store.setBool('preloadNextChapter.v1', preloadNextChapter));
      }
    }
    if (showLibraryFab != null) {
      this.showLibraryFab = showLibraryFab;
      if (store != null) {
        writes.add(store.setBool('showLibraryFab.v1', showLibraryFab));
      }
    }
    if (grid != null) layout = grid ? ShelfLayout.compact : ShelfLayout.list;
    if (layout != null) {
      this.layout = layout;
      if (store != null) writes.add(store.setString('layout', layout.name));
    }
    if (columns != null) {
      this.columns = columns.clamp(0, 8);
      if (store != null) writes.add(store.setInt('columns', this.columns));
    }
    notifyListeners();
    await Future.wait(writes);
  }

  Palette _presetPalette(ReaderPreset preset) {
    if (preset.eInk) return Palette.ink;
    if (preset.oled) return Palette.oled;
    final current = palette;
    return current == Palette.ink || current == Palette.oled
        ? Palette.system
        : current;
  }

  bool matchesPreset(ReaderPreset preset) =>
      fonts?.active == null &&
      serif == preset.serif &&
      size == preset.fontSize &&
      (leading - preset.lineHeight).abs() < .000001 &&
      sideMargin == preset.margin &&
      palette == _presetPalette(preset) &&
      (!(preset.eInk || preset.oled) ||
          (readerOptions.ink == null && readerOptions.paper == null));

  Future<void> applyPreset(ReaderPreset preset) async {
    final target = _presetPalette(preset);
    final resetColors = preset.eInk || preset.oled;
    await update(
      size: preset.fontSize,
      leading: preset.lineHeight,
      serif: preset.serif,
      palette: target == palette ? null : target,
    );
    // The E-Ink theme already disables animations through MediaQuery. Preserve
    // the reader's own motion preference for the next theme.
    await saveReaderOptions(
      readerOptions.copyWith(
        margin: preset.margin,
        resetInk: resetColors,
        resetPaper: resetColors,
      ),
    );
  }

  /// Restores reader typography and reading controls while keeping app theme,
  /// language, library layout, performance, and novel info preferences intact.
  Future<void> resetReaderDefaults() async {
    await update(
      size: 20,
      leading: 1.55,
      serif: true,
      showPageNumber: true,
      showCurrentTime: false,
      keepScreenOn: false,
      bilingualMode: false,
      bilingualLayout: BilingualLayout.interleaved,
      autoTranslateNext: false,
      preloadNextChapter: false,
    );
    await saveReaderOptions(const ReaderOptions());
  }

  /// Restores library shelf layout, columns, filters, sort and FAB defaults
  /// without changing books, categories, theme, or reader typography.
  Future<void> resetLibraryDisplayDefaults() async {
    await update(
      shelfView: '',
      layout: ShelfLayout.compact,
      columns: 0,
      showLibraryFab: false,
    );
  }

  /// Exports app theme settings and custom reader colors as portable JSON.
  String exportThemeJson() => const JsonEncoder.withIndent('  ').convert({
    'v': 1,
    'palette': palette.name,
    'trueBlackMode': trueBlackMode,
    'customPrimaryColor': customPrimaryColor,
    'customSecondaryColor': customSecondaryColor,
    'readerPaper': readerOptions.paper,
    'readerInk': readerOptions.ink,
  });

  static const _savedThemesKey = 'savedThemes.v1';
  static const _maxSavedThemes = 24;
  late List<SavedTheme> _savedThemes = _restoreSavedThemes(
    _store?.getString(_savedThemesKey),
  );
  List<SavedTheme> get savedThemes => List.unmodifiable(_savedThemes);

  static List<SavedTheme> _restoreSavedThemes(String? encoded) {
    if (encoded == null || encoded.isEmpty) return [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return [];
      final out = <SavedTheme>[];
      for (final item in decoded) {
        final parsed = SavedTheme.tryParse(item);
        if (parsed != null && out.length < _maxSavedThemes) out.add(parsed);
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<void> _persistSavedThemes() async {
    final store = _store;
    if (store == null) return;
    if (_savedThemes.isEmpty) {
      await store.remove(_savedThemesKey);
    } else {
      await store.setString(
        _savedThemesKey,
        jsonEncode([for (final t in _savedThemes) t.toJson()]),
      );
    }
  }

  Future<bool> saveCurrentTheme(String rawName) async {
    final name = rawName.trim();
    if (name.isEmpty || name.length > 48) return false;
    final entry = SavedTheme(
      name: name,
      palette: palette,
      trueBlackMode: trueBlackMode,
      customPrimaryColor: customPrimaryColor,
      customSecondaryColor: customSecondaryColor,
      readerPaper: readerOptions.paper,
      readerInk: readerOptions.ink,
    );
    final idx = _savedThemes.indexWhere(
      (t) => t.name.toLowerCase() == name.toLowerCase(),
    );
    if (idx >= 0) {
      _savedThemes[idx] = entry;
    } else {
      if (_savedThemes.length >= _maxSavedThemes) return false;
      _savedThemes.add(entry);
    }
    notifyListeners();
    await _persistSavedThemes();
    return true;
  }

  Future<void> applySavedTheme(SavedTheme theme) async {
    await update(
      palette: theme.palette,
      trueBlackMode: theme.trueBlackMode,
      customPrimaryColor: theme.customPrimaryColor,
      clearCustomPrimary: theme.customPrimaryColor == null,
      customSecondaryColor: theme.customSecondaryColor,
      clearCustomSecondary: theme.customSecondaryColor == null,
    );
    await saveReaderOptions(
      readerOptions.copyWith(
        paper: theme.readerPaper,
        ink: theme.readerInk,
        resetPaper: theme.readerPaper == null,
        resetInk: theme.readerInk == null,
      ),
    );
  }

  Future<void> deleteSavedTheme(String name) async {
    _savedThemes.removeWhere((t) => t.name.toLowerCase() == name.toLowerCase());
    notifyListeners();
    await _persistSavedThemes();
  }

  Future<void> clearSavedThemes() async {
    if (_savedThemes.isEmpty) return;
    _savedThemes = [];
    notifyListeners();
    await _persistSavedThemes();
  }

  /// Exports every saved custom theme as a portable JSON bundle.
  String exportAllThemesJson() => const JsonEncoder.withIndent('  ').convert({
    'v': 1,
    'themes': [for (final theme in _savedThemes) theme.toJson()],
  });

  /// Validates and applies a theme JSON payload or merges a multi-theme bundle.
  /// Returns false without mutating any preference when the input is malformed
  /// or unsupported.
  Future<bool> importThemeJson(String raw) async {
    int? parseColor(Object? value) {
      if (value == null) return null;
      if (value is! int || value < 0 || value > 0xFFFFFFFF) {
        throw const FormatException('Invalid color value');
      }
      return 0xFF000000 | (value & 0xFFFFFF);
    }

    final Palette parsedPalette;
    final bool parsedTrueBlack;
    final int? parsedPrimary;
    final int? parsedSecondary;
    final int? parsedPaper;
    final int? parsedInk;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return false;
      if (decoded['v'] != 1) return false;
      final bundle = decoded['themes'];
      if (bundle != null) {
        if (bundle is! List || bundle.isEmpty) return false;
        final imported = <SavedTheme>[];
        for (final item in bundle) {
          final parsed = SavedTheme.tryParse(item);
          if (parsed == null) return false;
          imported.add(parsed);
        }
        final merged = List<SavedTheme>.from(_savedThemes);
        for (final entry in imported) {
          final idx = merged.indexWhere(
            (t) => t.name.toLowerCase() == entry.name.toLowerCase(),
          );
          if (idx >= 0) {
            merged[idx] = entry;
          } else if (merged.length < _maxSavedThemes) {
            merged.add(entry);
          }
        }
        _savedThemes = merged;
        notifyListeners();
        await _persistSavedThemes();
        return true;
      }
      final paletteName = decoded['palette'];
      if (paletteName is! String) return false;
      parsedPalette = Palette.values.byName(paletteName);
      final rawTrueBlack = decoded['trueBlackMode'];
      if (rawTrueBlack != null && rawTrueBlack is! bool) return false;
      parsedTrueBlack = rawTrueBlack == true;
      parsedPrimary = parseColor(decoded['customPrimaryColor']);
      parsedSecondary = parseColor(decoded['customSecondaryColor']);
      parsedPaper = parseColor(decoded['readerPaper']);
      parsedInk = parseColor(decoded['readerInk']);
    } catch (_) {
      return false;
    }

    await update(
      palette: parsedPalette,
      trueBlackMode: parsedTrueBlack,
      customPrimaryColor: parsedPrimary,
      clearCustomPrimary: parsedPrimary == null,
      customSecondaryColor: parsedSecondary,
      clearCustomSecondary: parsedSecondary == null,
    );
    await saveReaderOptions(
      readerOptions.copyWith(
        paper: parsedPaper,
        ink: parsedInk,
        resetPaper: parsedPaper == null,
        resetInk: parsedInk == null,
      ),
    );
    return true;
  }
}

extension ReaderDisplayControls on ReadingPreferences {
  List<Widget> displayControls(
    BuildContext context, {
    EdgeInsetsGeometry? padding,
  }) {
    final labels = context.l10n;
    final hint = switch (DisplayRequest.support) {
      ScreenWakeSupport.available => null,
      ScreenWakeSupport.insecure => labels.readerWakeSecure,
      ScreenWakeSupport.unsupported => labels.readerWakeUnsupported,
    };
    Widget toggle(
      String label,
      bool value,
      Future<void> Function(bool) change, {
      String? unavailable,
    }) => SwitchListTile.adaptive(
      contentPadding: padding,
      title: Text(label),
      subtitle: unavailable == null ? null : Text(unavailable),
      value: unavailable == null && value,
      onChanged: unavailable == null
          ? (value) => savePreference(context, () => change(value))
          : null,
    );
    return [
      toggle(labels.showPageNumber, showPageNumber, (value) {
        return update(showPageNumber: value);
      }),
      toggle(labels.showCurrentTime, showCurrentTime, (value) {
        return update(showCurrentTime: value);
      }),
      toggle(
        labels.keepScreenOn,
        keepScreenOn,
        (value) => update(keepScreenOn: value),
        unavailable: hint,
      ),
      SwitchListTile.adaptive(
        contentPadding: padding,
        title: Text(labels.optionsPreloadNextChapter),
        subtitle: Text(labels.optionsPreloadNextChapterHint),
        value: preloadNextChapter,
        onChanged: (value) =>
            savePreference(context, () => update(preloadNextChapter: value)),
      ),
    ];
  }
}

extension ReaderTypography on ReadingPreferences {
  bool get supportsTextShadow => palette != Palette.ink;

  // Use the effective foreground after ReaderPaper's contrast correction.
  // Keep this paint effect out of page measurement and settings previews.
  TextStyle withReaderShadow(TextStyle style) {
    if (!readerOptions.textShadow || !supportsTextShadow) return style;
    final light = (style.color ?? Colors.black).computeLuminance() > .45;
    final color = (light ? Colors.black : Colors.white).withValues(alpha: .85);
    return style.copyWith(
      shadows: [
        for (final offset in const [
          Offset(-1, 0),
          Offset(1, 0),
          Offset(0, -1),
          Offset(0, 1),
        ])
          Shadow(color: color, offset: offset),
      ],
    );
  }

  ReaderTypeControls get typeControls => ReaderTypeControls(
    serif: serif,
    size: size,
    leading: leading,
    prose: prose,
    onChanged: update,
    options: readerOptions,
    fonts: fonts,
    saveOptions: saveReaderOptions,
  );

  TextStyle get prose => TextStyle(
    fontFamily: fonts?.active?.family ?? (serif ? serifReaderFamily : null),
    fontFamilyFallback: ReaderDesign.proseFallback,
    fontSize: size,
    height: (size * leading).round() / size,
    fontWeight: FontWeight(readerOptions.weight),
    letterSpacing: readerOptions.letterSpacingPx,
  );
}
