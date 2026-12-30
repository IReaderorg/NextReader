import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';
import 'platform/server_preferences.dart' show removePreferenceKeys;
import 'platform/validated_wifi.dart';
import 'features/library/domain/similar_titles.dart';
import 'features/preferences/presentation/reader_controls.dart';
import 'features/reader/display.dart';
import 'features/reader/domain/bilingual.dart';
import 'features/reader/domain/reader_backdrop.dart';
import 'features/reader/domain/reader_options.dart';
import 'features/reader/fonts.dart';
import 'features/translation/domain/shared_translation.dart';

part 'features/library/presentation/library_preferences.dart';

enum MiraAccessory { none, spectacles, scarf, crown }

enum AppTypeface { roboto, lora, reader }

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

// A portable theme references an already installed plugin by its opaque
// identity. Importing it must never add a repository or install a package.
final _themeIdentity = RegExp(r'^[0-9a-f]{64}$');

String? _pluginIdentity(Object? value) =>
    value is String && value.length == 64 && _themeIdentity.hasMatch(value)
    ? value
    : null;

final class SavedTheme {
  const SavedTheme({
    required this.name,
    required this.palette,
    this.pluginThemeKey,
    this.trueBlackMode = false,
    this.customPrimaryColor,
    this.customSecondaryColor,
    this.customToolbarColor,
    this.appTypeface = AppTypeface.roboto,
    this.readerPaper,
    this.readerInk,
  });

  final String name;
  final Palette palette;
  final String? pluginThemeKey;
  final bool trueBlackMode;
  final int? customPrimaryColor;
  final int? customSecondaryColor;
  final int? customToolbarColor;
  final AppTypeface appTypeface;
  final int? readerPaper;
  final int? readerInk;

  Map<String, Object?> toJson() => {
    'name': name,
    'palette': palette.name,
    if (pluginThemeKey != null) 'pluginThemeKey': pluginThemeKey,
    'trueBlackMode': trueBlackMode,
    'customPrimaryColor': customPrimaryColor,
    'customSecondaryColor': customSecondaryColor,
    if (customToolbarColor != null) 'customToolbarColor': customToolbarColor,
    if (appTypeface != AppTypeface.roboto) 'appTypeface': appTypeface.name,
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
    final plugin = _pluginIdentity(value['pluginThemeKey']);
    if (value['pluginThemeKey'] != null &&
        (plugin == null || palette != Palette.system)) {
      return null;
    }
    final rawTrueBlack = value['trueBlackMode'];
    if (rawTrueBlack != null && rawTrueBlack is! bool) return null;
    final primaryRaw = value['customPrimaryColor'];
    final secondaryRaw = value['customSecondaryColor'];
    final toolbarRaw = value['customToolbarColor'];
    final face = value['appTypeface'] ?? AppTypeface.roboto.name;
    if (face is! String || !AppTypeface.values.any((v) => v.name == face)) {
      return null;
    }
    final toolbar = _parseColor(toolbarRaw);
    final paperRaw = value['readerPaper'];
    final inkRaw = value['readerInk'];
    final primary = _parseColor(primaryRaw);
    final secondary = _parseColor(secondaryRaw);
    final paper = _parseColor(paperRaw);
    final ink = _parseColor(inkRaw);
    if ((primaryRaw != null && primary == null) ||
        (secondaryRaw != null && secondary == null) ||
        (toolbarRaw != null && toolbar == null) ||
        (paperRaw != null && paper == null) ||
        (inkRaw != null && ink == null)) {
      return null;
    }
    return SavedTheme(
      name: name,
      palette: palette,
      pluginThemeKey: plugin,
      trueBlackMode: rawTrueBlack == true,
      customPrimaryColor: primary,
      customSecondaryColor: secondary,
      customToolbarColor: toolbar,
      appTypeface: AppTypeface.values.byName(face),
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
    bool tablet = false,
    this.backdrop,
  }) : _initialType = (tablet ? ReaderPreset.tablet : ReaderPreset.all).first {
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
    : _initialType = parent._initialType,
      _store = null,
      backdrop = null,
      fonts = parent.fonts {
    bilingualMode = parent.bilingualMode;
    autoSaveTranslations = parent.autoSaveTranslations;
    applyGlossaryToTranslations = parent.applyGlossaryToTranslations;
    showTranslatedContent = parent.showTranslatedContent;
    readTranslatedAloud = parent.readTranslatedAloud;
    queueNextTranslation = parent.queueNextTranslation;
    autoTranslateNext = parent.autoTranslateNext;
    bilingualLayout = parent.bilingualLayout;
    _imageReadingMode = parent.imageReadingDefault;
    _videoLandscape = parent.videoLandscape;
    _captionDefaults = parent._captionDefaults;
    _captionLanguage = parent.captionLanguage;
    showHistoryTab = parent.showHistoryTab;
    maxPerformanceMode = parent.maxPerformanceMode;
    thumbnailQuality = parent.thumbnailQuality;
    disableHapticFeedback = parent.disableHapticFeedback;
    disableLoadingAnimations = parent.disableLoadingAnimations;
    hideNovelBackdrop = parent.hideNovelBackdrop;
    novelInfoFab = parent.novelInfoFab;
    relativeTime = parent.relativeTime;
    _palette = parent.palette;
    _pluginThemeKey = parent.pluginThemeKey;
    trueBlackMode = parent.trueBlackMode;
    customPrimaryColor = parent.customPrimaryColor;
    customSecondaryColor = parent.customSecondaryColor;
    customToolbarColor = parent.customToolbarColor;
    appTypeface = parent.appTypeface;
    materialYou = parent.materialYou;
    coverTheme = parent.coverTheme;
    _systemAccents = parent.systemAccents;
    downloadNewChapters = parent.downloadNewChapters;
    confirmExit = parent.confirmExit;
    preloadOnWifi = parent.preloadOnWifi;
    preloadNextChapter = parent.preloadNextChapter;
    preferredQuoteStyle = parent.preferredQuoteStyle;
    showCharacterArtInDetails = parent.showCharacterArtInDetails;
    leaderboardRefresh = parent.leaderboardRefresh;
    donationLeaderboardRefresh = parent.donationLeaderboardRefresh;
    onlyUpdateOnFinding = parent.onlyUpdateOnFinding;
    showLastUpdateTime = parent.showLastUpdateTime;
    showLibraryFab = parent.showLibraryFab;
    showMira = parent.showMira;
    showReadingJourney = parent.showReadingJourney;
    miraAccessory = parent.miraAccessory;
    similarTitles = parent.similarTitles;
    sharedTranslation = parent.sharedTranslation;
  }

  static const _fontKey = 'readerFont.v1';
  late final ReaderFonts? fonts;

  Future<void> _saveFont(String? value) async {
    final store = _store;
    if (store == null) return;
    final catalog = fonts?.catalog;
    if (value == null && catalog != null) {
      // The preference cache belongs to this window. Only SQLite knows
      // whether another client selected a different face since it loaded.
      final previous = fonts?.selected;
      if (previous != null) await catalog.deselect(previous);
      await store.reload();
      return;
    }
    final saved = value == null
        ? await store.remove(_fontKey)
        : await store.setString(_fontKey, value);
    if (!saved) throw StateError('Could not save the selected font.');
  }

  final SharedPreferences? _store;
  final ReaderBackdropStore? backdrop;

  static const _defaultChapterViewKey = 'defaultChapterView.v1';
  final _sessionViews = <int, String>{};
  final _savingViews = <String>{};
  late String? _defaultChapterView = switch (_store?.get(
    _defaultChapterViewKey,
  )) {
    final String value when value.length <= 1024 => value,
    _ => null,
  };

  String? get defaultChapterView => _defaultChapterView;

  String? _ownChapterView(int bookId) {
    final stored = _store?.get('chapterView.v1.$bookId');
    return stored is String ? stored : _sessionViews[bookId];
  }

  bool hasChapterView(int bookId) => _ownChapterView(bookId) != null;

  String? chapterView(int bookId) =>
      _ownChapterView(bookId) ?? defaultChapterView;

  Future<void> saveDefaultChapterView(String value) async {
    if (incognito) throw StateError('chapterView.private');
    if (defaultChapterView == value) return;
    await _writeView(_defaultChapterViewKey, value);
    _defaultChapterView = value;
    notifyListeners();
  }

  Future<void> clearChapterView(int bookId) async {
    if (incognito) throw StateError('chapterView.private');
    await _writeView('chapterView.v1.$bookId', null);
    _sessionViews.remove(bookId);
  }

  Future<void> saveChapterView(int bookId, String value) async {
    await _writeView('chapterView.v1.$bookId', value);
    if (_store == null) _sessionViews[bookId] = value;
  }

  Future<void> _writeView(String key, String? value) async {
    if (value != null && value.length > 1024) {
      throw ArgumentError('chapterView.limit');
    }
    final store = _store;
    if (store == null) return;
    if (!_savingViews.add(key)) throw StateError('chapterView.busy');
    try {
      final saved = value == null
          ? await store.remove(key)
          : await store.setString(key, value);
      if (!saved) throw StateError('chapterView.unavailable');
    } finally {
      _savingViews.remove(key);
    }
  }

  static const _updaterKey = 'appUpdater.v1';
  static const _noticesKey = 'appUpdateNotices.v1';
  static const _nextCheckKey = 'appUpdateNextCheck.v1';
  static const _skipKey = 'appUpdateSkip.v1';
  bool _updateEnabled(String key) {
    final saved = _store?.get(key);
    return saved == null || saved == true;
  }

  late bool appUpdater = _updateEnabled(_updaterKey);
  late bool appUpdateNotices = _updateEnabled(_noticesKey);
  late Object? _nextCheck = _store?.get(_nextCheckKey);
  late Object? _skippedRelease = _store?.get(_skipKey);
  bool savingAppUpdater = false;

  bool acceptsRelease(String version) => _skippedRelease != version;

  Future<void> saveAppUpdater(bool enabled, {required bool notices}) async {
    if (savingAppUpdater) return;
    void apply() {
      if (notices) {
        appUpdateNotices = enabled;
      } else {
        appUpdater = enabled;
      }
    }

    savingAppUpdater = true;
    if (!enabled) apply();
    notifyListeners();
    try {
      final store = _store;
      if (store != null &&
          !await store.setBool(notices ? _noticesKey : _updaterKey, enabled)) {
        throw StateError('Could not save update preferences.');
      }
      if (enabled) apply();
    } finally {
      savingAppUpdater = false;
      notifyListeners();
    }
  }

  Future<bool> reserveReleaseCheck({bool remindLater = false}) async {
    final now = DateTime.now();
    final next = _nextCheck;
    if (!remindLater && next is int && next > now.millisecondsSinceEpoch) {
      return false;
    }
    final due = now
        .add(Duration(days: remindLater ? 7 : 1))
        .millisecondsSinceEpoch;
    _nextCheck = due;
    final store = _store;
    return store == null || await store.setInt(_nextCheckKey, due);
  }

  Future<bool> skipRelease(String version) async {
    final store = _store;
    _skippedRelease = version;
    return store == null || await store.setString(_skipKey, version);
  }

  static const _readingRefreshKey = 'leaderboardRealtimeEnabled.v1';
  static const _donationRefreshKey = 'donationLeaderboardRealtimeEnabled.v1';
  late bool leaderboardRefresh = _store?.get(_readingRefreshKey) == true;
  late bool donationLeaderboardRefresh =
      _store?.get(_donationRefreshKey) == true;
  bool savingLeaderboardRefresh = false;

  Future<void> saveLeaderboardRefresh(
    bool value, {
    required bool donations,
  }) async {
    if (savingLeaderboardRefresh) return;
    final key = donations ? _donationRefreshKey : _readingRefreshKey;
    void setEnabled(bool enabled) {
      if (donations) {
        donationLeaderboardRefresh = enabled;
      } else {
        leaderboardRefresh = enabled;
      }
    }

    savingLeaderboardRefresh = true;
    // Stop immediately on opt-out. Start only after the preference is saved.
    if (!value) setEnabled(false);
    notifyListeners();
    try {
      final store = _store;
      if (store != null && !await store.setBool(key, value)) {
        throw StateError('Could not save leaderboard refresh.');
      }
      if (value) setEnabled(true);
    } finally {
      savingLeaderboardRefresh = false;
      notifyListeners();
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

  static const _shareKey = 'communityTranslation.v1';
  late SharingOptions sharedTranslation = _loadSharing();

  SharingOptions _loadSharing() {
    final values = _store?.get(_shareKey);
    if (values is! List<String> ||
        (values.length != 6 && values.length != 8 && values.length != 9) ||
        values[0].length > 12 ||
        values[1].length > 48) {
      return const SharingOptions();
    }
    final rating = double.tryParse(values[2]);
    return SharingOptions(
      language: values[0],
      contributor: values[1],
      minimumRating:
          rating != null && rating.isFinite && rating >= 0 && rating <= 5
          ? rating
          : 0,
      askCommunityFirst: values[3] == '1',
      offerContribution: values[4] == '1',
      aiOnly: values[5] != '0',
      showContributorBadge: values.length == 6 || values[6] != '0',
      showMature: values.length >= 8 && values[7] == '1',
      autoShare: values.length == 9 && values[8] == '1',
    );
  }

  Future<void> saveSharing(SharingOptions value) async {
    final store = _store;
    if (store != null &&
        !await store.setStringList(_shareKey, [
          value.language,
          value.contributor,
          value.minimumRating.toString(),
          value.askCommunityFirst ? '1' : '0',
          value.offerContribution ? '1' : '0',
          value.aiOnly ? '1' : '0',
          value.showContributorBadge ? '1' : '0',
          value.showMature ? '1' : '0',
          value.autoShare ? '1' : '0',
        ])) {
      throw StateError('Could not save translation preferences.');
    }
    sharedTranslation = value;
    notifyListeners();
  }

  static const _similarKey = 'similarTitles.v1';
  late SimilarOptions similarTitles = _loadSimilarTitles();

  SimilarOptions _loadSimilarTitles() {
    final stored = _store?.get(_similarKey);
    if (stored is! List<String> || stored.length != 5) {
      return const SimilarOptions();
    }
    return SimilarOptions(
      enabled: stored[0] == '1',
      exploreOnly: stored[1] != '0',
      source: SimilarScope.values.firstWhere(
        (option) => option.name == stored[2],
        orElse: () => SimilarScope.same,
      ),
      match: SimilarMatch.values.firstWhere(
        (option) => option.name == stored[3],
        orElse: () => SimilarMatch.name,
      ),
      limit: switch (stored[4]) {
        '5' => 5,
        '15' => 15,
        _ => 10,
      },
    );
  }

  Future<void> saveSimilarTitles(SimilarOptions value) async {
    final store = _store;
    if (store != null &&
        !await store.setStringList(_similarKey, [
          value.enabled ? '1' : '0',
          value.exploreOnly ? '1' : '0',
          value.source.name,
          value.match.name,
          value.limit.toString(),
        ])) {
      throw StateError('Could not save similar title preferences.');
    }
    similarTitles = value;
    notifyListeners();
  }

  Future<void> saveBrowseLayout(ShelfLayout value) async {
    final store = _store;
    if (store != null &&
        !await store.setString('browseLayout.v1', value.name)) {
      throw StateError('Could not save the browsing layout.');
    }
    browseLayout = value;
    notifyListeners();
  }

  Palette get palette {
    final name = _store?.getString('palette');
    if (name == null) return _palette;
    return Palette.values.firstWhere(
      (p) => p.name == name,
      orElse: () => _palette,
    );
  }

  Palette _palette = Palette.system;
  static const _pluginThemePreference = 'pluginTheme.v1';
  late String? _pluginThemeKey = _pluginIdentity(
    _store?.get(_pluginThemePreference),
  );
  String? get pluginThemeKey =>
      _pluginThemeKey != null && palette == Palette.system
      ? _pluginThemeKey
      : null;
  final ReaderPreset _initialType;
  late double size = ReaderPreset.boundedSize(
    _store?.getDouble('size') ?? _initialType.fontSize,
  );
  late double leading = _initialLeading();

  double _initialLeading() {
    final stored = _store?.getDouble('leading');
    final value =
        stored ??
        (_store?.containsKey('size') == true ? 1.55 : _initialType.lineHeight);
    final raw = value * size;
    final line = ReaderPreset.boundedLine(raw, size);
    return line == raw ? value : line / size;
  }

  static const _readerKey = 'readerOptions.v1';
  late ReaderOptions _readerOptions = _store?.containsKey(_readerKey) == true
      ? ReaderOptions.restore(_store?.get(_readerKey))
      : const ReaderOptions(paragraphGap: 4);
  ReaderOptions get readerOptions => _readerOptions;
  double get sideMargin =>
      readerOptions.margin?.toDouble() ?? size.clamp(12, 32);
  double get verticalMargin =>
      readerOptions.verticalMargin?.toDouble() ??
      (size * .8).roundToDouble().clamp(8, 24);

  static const _videoLandscapeKey = 'videoLandscape.v1';
  late bool _videoLandscape = _store?.get(_videoLandscapeKey) != false;
  bool get videoLandscape => _videoLandscape;
  bool _savingVideoLandscape = false;
  bool get savingVideoLandscape => _savingVideoLandscape;

  Future<void> saveVideoLandscape(bool value) async {
    if (incognito || _savingVideoLandscape) {
      throw StateError('Cannot change the video orientation right now.');
    }
    final previous = _videoLandscape;
    if (value == previous) return;
    _savingVideoLandscape = true;
    _videoLandscape = value;
    notifyListeners();
    try {
      if (await _store?.setBool(_videoLandscapeKey, value) == false) {
        throw StateError('Could not save video orientation.');
      }
    } catch (_) {
      _videoLandscape = previous;
      rethrow;
    } finally {
      _savingVideoLandscape = false;
      if (hasListeners) notifyListeners();
    }
  }

  // Keep the two caption choices together. Tracks and media identity are
  // deliberately session-only, including when a style becomes the default.
  static const _captionKey = 'captionAppearance.v1';
  static const _captionSizes = {'standard', 'compact', 'large', 'extraLarge'};
  static const _captionContrasts = {'standard', 'solid', 'yellow'};

  static (String, String) _restoreCaptionStyle(Object? raw) {
    if (raw is String && raw.length <= 32) {
      final values = raw.split('/');
      if (values.length == 2 &&
          _captionSizes.contains(values.first) &&
          _captionContrasts.contains(values.last)) {
        return (values.first, values.last);
      }
    }
    return ('standard', 'standard');
  }

  late (String, String) _captionDefaults = _restoreCaptionStyle(
    _store?.get(_captionKey),
  );
  String get captionSize => _captionDefaults.$1;
  String get captionContrast => _captionDefaults.$2;
  bool _savingCaptionDefaults = false;

  // Save only the language, never the provider, title or track identity.
  static const _captionLanguageKey = 'captionLanguage.v1';
  late String _captionLanguage = switch (_store?.get(_captionLanguageKey)) {
    '' => '',
    String tag => AppStrings.localeFor(tag)?.toLanguageTag() ?? 'en',
    _ => 'en',
  };
  String get captionLanguage => _captionLanguage;
  bool _savingCaptionLanguage = false;

  Future<void> saveCaptionLanguage(String tag) async {
    if (incognito || _savingCaptionLanguage) {
      throw StateError('Cannot save the subtitle language right now.');
    }
    if (tag.isNotEmpty && AppStrings.localeFor(tag)?.toLanguageTag() != tag) {
      throw ArgumentError('Invalid subtitle language.');
    }
    if (tag == _captionLanguage) return;
    _savingCaptionLanguage = true;
    try {
      if (await _store?.setString(_captionLanguageKey, tag) == false) {
        throw StateError('Could not save subtitle language.');
      }
      _captionLanguage = tag;
      notifyListeners();
    } finally {
      _savingCaptionLanguage = false;
    }
  }

  Future<void> saveCaptionDefaults({
    required String size,
    required String contrast,
  }) async {
    if (!_captionSizes.contains(size) ||
        !_captionContrasts.contains(contrast)) {
      throw ArgumentError('Invalid caption style.');
    }
    if (incognito || _savingCaptionDefaults) {
      throw StateError('Cannot change the saved caption style right now.');
    }
    if (_captionDefaults == (size, contrast)) return;
    _savingCaptionDefaults = true;
    try {
      final store = _store;
      if (store != null &&
          !await store.setString(_captionKey, '$size/$contrast')) {
        throw StateError('Could not save caption style.');
      }
      _captionDefaults = (size, contrast);
      notifyListeners();
    } finally {
      _savingCaptionDefaults = false;
    }
  }

  static const _imageModeKey = 'imageReadingMode.v1';
  late String _imageReadingMode = switch (_store?.get(_imageModeKey)) {
    'rtl' => 'rtl',
    'webtoon' => 'webtoon',
    'ltr' => 'ltr',
    _ => 'source',
  };

  /// Keep the provider hint distinct from an explicit left-to-right choice.
  String get imageReadingDefault => _imageReadingMode;
  String get imageReadingMode => imageModeFor('ltr');
  String imageModeFor(String suggested) =>
      _imageReadingMode == 'source' ? suggested : _imageReadingMode;

  Future<void> saveImageReadingMode(String mode) async {
    if (!const {'source', 'ltr', 'rtl', 'webtoon'}.contains(mode)) {
      throw ArgumentError.value(mode, 'mode');
    }
    if (mode == _imageReadingMode) return;
    final previous = _imageReadingMode;
    _imageReadingMode = mode;
    notifyListeners();
    try {
      final store = _store;
      if (store != null && !await store.setString(_imageModeKey, mode)) {
        throw StateError('Could not save page layout.');
      }
    } catch (_) {
      if (_imageReadingMode == mode) {
        _imageReadingMode = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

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
    orElse: () => _store?.containsKey('bilingualMode') == true
        ? BilingualLayout.interleaved
        : BilingualLayout.sideBySide,
  );
  // Earlier releases showed a translation on initial entry. Honor any
  // explicit bilingual or advance choice, without opting into network jobs.
  late bool autoSaveTranslations =
      _store?.getBool('autoSaveTranslations.v1') ?? true;
  late bool applyGlossaryToTranslations =
      _store?.getBool('applyGlossaryToTranslations.v1') ?? true;
  late bool showTranslatedContent =
      _store?.getBool('showTranslatedContent.v1') ??
      (bilingualMode || (_store?.containsKey('autoTranslateNext') ?? false));
  late bool readTranslatedAloud =
      _store?.getBool('readTranslatedAloud.v1') ?? false;
  late bool queueNextTranslation =
      _store?.getBool('queueNextTranslation.v1') ?? false;
  late bool autoTranslateNext = _store?.getBool('autoTranslateNext') ?? false;
  late bool showHistoryTab = _store?.getBool('showHistoryTab.v1') ?? true;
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
  late int? customToolbarColor = _store?.getInt('customToolbarColor.v1');
  late bool materialYou = _store?.getBool('materialYou.v1') ?? false;
  late bool coverTheme = _store?.getBool('coverTheme.v1') ?? false;
  List<int>? _systemAccents;
  List<int>? get systemAccents => _systemAccents;

  void setSystemAccents(List<int>? colors) {
    if (listEquals(_systemAccents, colors)) return;
    _systemAccents = colors == null ? null : List<int>.unmodifiable(colors);
    notifyListeners();
  }

  late AppTypeface appTypeface = AppTypeface.values.firstWhere(
    (face) => face.name == _store?.getString('appTypeface.v1'),
    orElse: () => AppTypeface.roboto,
  );

  String appFontFamily(AppTypeface face) => switch (face) {
    AppTypeface.roboto => sansReaderFamily,
    AppTypeface.lora => serifReaderFamily,
    AppTypeface.reader =>
      fonts?.active?.family ?? (serif ? serifReaderFamily : sansReaderFamily),
  };

  late bool downloadNewChapters =
      _store?.getBool('downloadNewChapters.v1') ?? false;
  late bool confirmExit = _store?.getBool('confirmExit.v1') ?? false;
  late bool preloadOnWifi = _store?.getBool('preloadOnWifi.v1') ?? false;
  late bool preloadNextChapter =
      _store?.getBool('preloadNextChapter.v1') ?? false;
  late String preferredQuoteStyle =
      _store?.getString('preferredQuoteStyle.v1') ?? 'gradientSunset';

  Future<void> savePreferredQuoteStyle(String value) async {
    if (preferredQuoteStyle == value) return;
    final store = _store;
    if (store != null &&
        !await store.setString('preferredQuoteStyle.v1', value)) {
      throw StateError('quote.style');
    }
    preferredQuoteStyle = value;
  }

  late bool showCharacterArtInDetails =
      _store?.getBool('showCharacterArtInDetails.v1') ?? false;
  late bool onlyUpdateOnFinding =
      _store?.getBool('onlyUpdateOnFinding.v1') ?? false;
  late bool showLastUpdateTime =
      _store?.getBool('showLastUpdateTime.v1') ?? true;
  late bool showReadingJourney =
      _store?.getBool('showReadingJourney.v1') ?? true;
  late bool showMira = _store?.getBool('showMira.v1') ?? true;
  static final _miraChoices = MiraAccessory.values.map((e) => e.name).toSet();
  late String miraAccessory = switch (_store?.get('miraAccessory.v1')) {
    final String choice when _miraChoices.contains(choice) => choice,
    _ => 'none',
  };
  late bool showLibraryFab = _store?.getBool('showLibraryFab.v1') ?? false;

  bool get reduceMotion => palette == Palette.ink || maxPerformanceMode;
  bool get staticLoading => reduceMotion || disableLoadingAnimations;
  bool get hapticsDisabled => maxPerformanceMode || disableHapticFeedback;
  ThumbnailQuality get effectiveThumbnailQuality =>
      maxPerformanceMode ? ThumbnailQuality.low : thumbnailQuality;

  int coverDecodeBudget(double logicalWidth, double devicePixelRatio) =>
      (logicalWidth * devicePixelRatio).ceil().clamp(
        1,
        effectiveThumbnailQuality.maxPixels,
      );

  late ShelfLayout layout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.getString('layout'),
    orElse: () => _store?.getBool('grid') == false
        ? ShelfLayout.list
        : ShelfLayout.compact,
  );
  bool get grid => layout != ShelfLayout.list;
  static const defaultPortraitColumns = 3;
  static const defaultLandscapeColumns = 5;

  // Before per-orientation settings a saved column count applied in both
  // orientations. Keep even an explicit Auto (0) until the reader changes it.
  late int columns = (_store?.getInt('columns') ?? defaultPortraitColumns)
      .clamp(0, 8);
  late int landscapeColumns =
      (_store?.getInt('columnsLandscape.v1') ??
              _store?.getInt('columns') ??
              defaultLandscapeColumns)
          .clamp(0, 8);

  int columnsFor(Orientation orientation) =>
      orientation == Orientation.landscape ? landscapeColumns : columns;

  static const _libraryModesKey = 'libraryModes.v1';
  Completer<void>? _resettingLibrary;
  int _displayWrites = 0;
  bool _savingModes = false;
  late LibraryModes _libraryModes = _readLibraryModes();
  LibraryModes get libraryModes => _libraryModes;

  LibraryModes _readLibraryModes() {
    final value = _store?.get(_libraryModesKey);
    if (value is! String || value.length > 8192) return LibraryModes();
    try {
      final record = jsonDecode(value);
      if (record is! Map<String, Object?>) return LibraryModes();
      final tabs = record['visible'];
      final styles = record['styles'];
      final initial = LibraryMode.values.asNameMap()[record['initial']];
      if (tabs is! List || initial == null) return LibraryModes();
      return LibraryModes(
        enabled: record['enabled'] == true,
        initial: initial,
        visible: LibraryMode.values.where((mode) => tabs.contains(mode.name)),
        styles: {
          if (styles is Map<String, Object?>)
            for (final mode in LibraryMode.values)
              if (styles[mode.name] case final Map<String, Object?> style)
                mode: LibraryStyle._restore(style),
        },
      );
    } on FormatException {
      return LibraryModes();
    }
  }

  Future<void> saveLibraryModes(LibraryModes value) async {
    if (_savingModes || _resettingLibrary != null) {
      throw StateError('The library display is being updated.');
    }
    _savingModes = true;
    try {
      final store = _store;
      if (store != null &&
          !await store.setString(
            _libraryModesKey,
            jsonEncode(value._record()),
          )) {
        throw StateError('Could not save the library display.');
      }
      _libraryModes = value;
      notifyListeners();
    } finally {
      _savingModes = false;
    }
  }

  Future<void> update({
    Palette? palette,
    String? pluginThemeKey,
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
    bool? autoSaveTranslations,
    bool? applyGlossaryToTranslations,
    bool? showTranslatedContent,
    bool? readTranslatedAloud,
    bool? queueNextTranslation,
    bool? autoTranslateNext,
    bool? showHistoryTab,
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
    int? customToolbarColor,
    bool clearCustomToolbar = false,
    AppTypeface? appTypeface,
    bool? materialYou,
    bool? coverTheme,
    bool? downloadNewChapters,
    bool? confirmExit,
    bool? preloadOnWifi,
    bool? preloadNextChapter,
    bool? showCharacterArtInDetails,
    bool? onlyUpdateOnFinding,
    bool? showLastUpdateTime,
    bool? showLibraryFab,
    bool? showMira,
    bool? showReadingJourney,
    String? miraAccessory,
    bool? grid,
    ShelfLayout? layout,
    int? columns,
    int? landscapeColumns,
  }) async {
    final changesDisplay =
        shelfView != null ||
        grid != null ||
        layout != null ||
        columns != null ||
        landscapeColumns != null ||
        showLastUpdateTime != null ||
        showLibraryFab != null;
    if (changesDisplay) {
      while (_resettingLibrary != null) {
        await _resettingLibrary!.future;
      }
    }
    final store = _store;
    final writes = <Future<bool>>[];
    if (miraAccessory != null && !_miraChoices.contains(miraAccessory)) {
      throw const FormatException('Invalid Mira accessory');
    }
    if (pluginThemeKey != null) {
      if (_pluginIdentity(pluginThemeKey) == null) {
        throw const FormatException('Invalid theme identity');
      }
      // Older clients and clients without the plugin keep a working palette.
      palette = Palette.system;
    }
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
      if (_pluginThemeKey != pluginThemeKey) {
        _pluginThemeKey = pluginThemeKey;
        if (store != null) {
          writes.add(
            pluginThemeKey == null
                ? store.remove(_pluginThemePreference)
                : store.setString(_pluginThemePreference, pluginThemeKey),
          );
        }
      }
      if (store != null) writes.add(store.setString('palette', palette.name));
    }
    if (size != null || leading != null) {
      final nextSize = ReaderPreset.boundedSize(size ?? this.size);
      final ratio = leading ?? this.leading;
      final raw = nextSize * ratio;
      final height = ReaderPreset.boundedLine(raw, nextSize);
      this.size = nextSize;
      this.leading = height == raw ? ratio : height / nextSize;
      if (store != null) {
        writes.add(store.setDouble('size', nextSize));
        writes.add(store.setDouble('leading', this.leading));
      }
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
    // Capture the legacy defaults before writing either of the old flags.
    // Otherwise a first toggle could look like an upgrade on the next launch.
    if (store != null && (bilingualMode != null || autoTranslateNext != null)) {
      if (!store.containsKey('showTranslatedContent.v1')) {
        showTranslatedContent ??= this.showTranslatedContent;
      }
      if (bilingualMode != null && !store.containsKey('bilingualLayout.v1')) {
        bilingualLayout ??= this.bilingualLayout;
      }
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
    if (autoSaveTranslations != null) {
      this.autoSaveTranslations = autoSaveTranslations;
      if (store != null) {
        writes.add(
          store.setBool('autoSaveTranslations.v1', autoSaveTranslations),
        );
      }
    }
    if (applyGlossaryToTranslations != null) {
      this.applyGlossaryToTranslations = applyGlossaryToTranslations;
      if (store != null) {
        writes.add(
          store.setBool(
            'applyGlossaryToTranslations.v1',
            applyGlossaryToTranslations,
          ),
        );
      }
    }
    if (showTranslatedContent != null) {
      this.showTranslatedContent = showTranslatedContent;
      if (store != null) {
        writes.add(
          store.setBool('showTranslatedContent.v1', showTranslatedContent),
        );
      }
    }
    if (readTranslatedAloud != null) {
      this.readTranslatedAloud = readTranslatedAloud;
      if (store != null) {
        writes.add(
          store.setBool('readTranslatedAloud.v1', readTranslatedAloud),
        );
      }
    }
    if (queueNextTranslation != null) {
      this.queueNextTranslation = queueNextTranslation;
      if (store != null) {
        writes.add(
          store.setBool('queueNextTranslation.v1', queueNextTranslation),
        );
      }
    }
    if (autoTranslateNext != null) {
      this.autoTranslateNext = autoTranslateNext;
      if (store != null) {
        writes.add(store.setBool('autoTranslateNext', autoTranslateNext));
      }
    }
    if (showHistoryTab != null) {
      this.showHistoryTab = showHistoryTab;
      if (store != null) {
        writes.add(store.setBool('showHistoryTab.v1', showHistoryTab));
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
    if (materialYou != null) {
      this.materialYou = materialYou;
      if (store != null) {
        writes.add(store.setBool('materialYou.v1', materialYou));
      }
    }
    if (coverTheme != null) {
      this.coverTheme = coverTheme;
      if (store != null) writes.add(store.setBool('coverTheme.v1', coverTheme));
    }
    if (appTypeface != null) {
      this.appTypeface = appTypeface;
      if (store != null) {
        writes.add(store.setString('appTypeface.v1', appTypeface.name));
      }
    }
    if (clearCustomToolbar) {
      this.customToolbarColor = null;
      if (store != null) writes.add(store.remove('customToolbarColor.v1'));
    } else if (customToolbarColor != null) {
      final normalized = 0xFF000000 | (customToolbarColor & 0xFFFFFF);
      this.customToolbarColor = normalized;
      if (store != null) {
        writes.add(store.setInt('customToolbarColor.v1', normalized));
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
    if (downloadNewChapters != null) {
      this.downloadNewChapters = downloadNewChapters;
      if (store != null) {
        writes.add(
          store.setBool('downloadNewChapters.v1', downloadNewChapters),
        );
      }
    }
    if (confirmExit != null) {
      this.confirmExit = confirmExit;
      if (store != null) {
        writes.add(store.setBool('confirmExit.v1', confirmExit));
      }
    }
    if (preloadOnWifi != null || preloadNextChapter == false) {
      this.preloadOnWifi = preloadNextChapter != false && preloadOnWifi == true;
      if (store != null) {
        writes.add(store.setBool('preloadOnWifi.v1', this.preloadOnWifi));
      }
    }
    if (preloadNextChapter != null) {
      this.preloadNextChapter = preloadNextChapter;
      if (store != null) {
        writes.add(store.setBool('preloadNextChapter.v1', preloadNextChapter));
      }
    }
    if (showCharacterArtInDetails != null) {
      this.showCharacterArtInDetails = showCharacterArtInDetails;
      if (store != null) {
        writes.add(
          store.setBool(
            'showCharacterArtInDetails.v1',
            showCharacterArtInDetails,
          ),
        );
      }
    }
    if (onlyUpdateOnFinding != null) {
      this.onlyUpdateOnFinding = onlyUpdateOnFinding;
      if (store != null) {
        writes.add(
          store.setBool('onlyUpdateOnFinding.v1', onlyUpdateOnFinding),
        );
      }
    }
    if (showLastUpdateTime != null) {
      this.showLastUpdateTime = showLastUpdateTime;
      if (store != null) {
        writes.add(store.setBool('showLastUpdateTime.v1', showLastUpdateTime));
      }
    }
    if (showReadingJourney != null) {
      this.showReadingJourney = showReadingJourney;
      if (store != null) {
        writes.add(store.setBool('showReadingJourney.v1', showReadingJourney));
      }
    }
    if (showMira != null) {
      this.showMira = showMira;
      if (store != null) writes.add(store.setBool('showMira.v1', showMira));
    }
    if (miraAccessory != null) {
      this.miraAccessory = miraAccessory;
      if (store != null) {
        writes.add(store.setString('miraAccessory.v1', miraAccessory));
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
    if (columns != null || landscapeColumns != null) {
      // Capture the legacy fallback before writing the new portrait value.
      this.landscapeColumns = (landscapeColumns ?? this.landscapeColumns).clamp(
        0,
        8,
      );
      if (store != null) {
        writes.add(store.setInt('columnsLandscape.v1', this.landscapeColumns));
      }
      if (columns != null) {
        this.columns = columns.clamp(0, 8);
        if (store != null) writes.add(store.setInt('columns', this.columns));
      }
    }
    if (changesDisplay) _displayWrites++;
    try {
      notifyListeners();
      await Future.wait(writes);
    } finally {
      if (changesDisplay) _displayWrites--;
    }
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
      (fonts?.active == null || fonts?.active?.name == preset.fontName) &&
      serif == preset.serif &&
      size == preset.fontSize &&
      (leading - preset.lineHeight).abs() < .000001 &&
      sideMargin == preset.margin &&
      (readerOptions.rightMargin ?? sideMargin) == preset.margin &&
      (preset.paragraphGap == null ||
          paragraphSpace == preset.paragraphGap &&
              readerOptions.paragraphIndent == preset.indent &&
              readerOptions.weight == preset.weight &&
              readerOptions.letterSpacing == preset.letterSpacing) &&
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
        rightMargin: readerOptions.rightMargin == null ? null : preset.margin,
        paragraphGap: preset.paragraphGap,
        paragraphIndent: preset.indent,
        weight: preset.weight,
        letterSpacing: preset.letterSpacing,
        resetInk: resetColors,
        resetPaper: resetColors,
      ),
    );
  }

  /// Restores reader typography and reading controls while keeping app theme,
  /// language, library layout, performance, and novel info preferences intact.
  Future<void> resetReaderDefaults() async {
    await update(
      size: _initialType.fontSize,
      leading: _initialType.lineHeight,
      serif: true,
      showPageNumber: true,
      showCurrentTime: false,
      keepScreenOn: false,
      bilingualMode: false,
      bilingualLayout: BilingualLayout.sideBySide,
      autoSaveTranslations: true,
      applyGlossaryToTranslations: true,
      showTranslatedContent: false,
      readTranslatedAloud: false,
      queueNextTranslation: false,
      autoTranslateNext: false,
      preloadNextChapter: false,
    );
    await saveReaderOptions(const ReaderOptions(paragraphGap: 4));
    await saveImageReadingMode('source');
  }

  /// Per-media styles override the general layout. Clear both sets and the
  /// older grid fallback together, without touching books or reader settings.
  Future<void> resetLibraryDisplayDefaults() async {
    if (_displayWrites != 0 || _savingModes || _resettingLibrary != null) {
      throw StateError('The library display is being updated.');
    }
    final pending = _resettingLibrary = Completer<void>();
    try {
      final store = _store;
      if (store != null) {
        await removePreferenceKeys(store, const {
          _libraryModesKey,
          'shelfView.v1',
          'layout',
          'grid',
          'columns',
          'columnsLandscape.v1',
          'showLastUpdateTime.v1',
          'showLibraryFab.v1',
        });
      }
      _libraryModes = LibraryModes();
      shelfView = '';
      layout = ShelfLayout.compact;
      columns = defaultPortraitColumns;
      landscapeColumns = defaultLandscapeColumns;
      showLastUpdateTime = true;
      showLibraryFab = false;
      notifyListeners();
    } finally {
      _resettingLibrary = null;
      pending.complete();
    }
  }

  /// Exports app theme settings and custom reader colors as portable JSON.
  String exportThemeJson() => const JsonEncoder.withIndent('  ').convert({
    'v': 1,
    'palette': palette.name,
    if (pluginThemeKey != null) 'pluginThemeKey': pluginThemeKey,
    'trueBlackMode': trueBlackMode,
    'customPrimaryColor': customPrimaryColor,
    'customSecondaryColor': customSecondaryColor,
    if (customToolbarColor != null) 'customToolbarColor': customToolbarColor,
    if (appTypeface != AppTypeface.roboto) 'appTypeface': appTypeface.name,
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

  bool _savingThemes = false;

  Future<void> _persistSavedThemes(List<SavedTheme> next) async {
    if (_savingThemes) throw StateError('A theme change is in progress.');
    _savingThemes = true;
    try {
      final store = _store;
      if (store != null) {
        final written = next.isEmpty
            ? await store.remove(_savedThemesKey)
            : await store.setString(
                _savedThemesKey,
                jsonEncode([for (final theme in next) theme.toJson()]),
              );
        if (!written) throw StateError('Could not store saved themes.');
      }
      _savedThemes = next;
      notifyListeners();
    } finally {
      _savingThemes = false;
    }
  }

  Future<bool> saveCurrentTheme(String rawName) async {
    final name = rawName.trim();
    if (name.isEmpty || name.length > 48) return false;
    final entry = SavedTheme(
      name: name,
      palette: palette,
      pluginThemeKey: pluginThemeKey,
      trueBlackMode: trueBlackMode,
      customPrimaryColor: customPrimaryColor,
      customSecondaryColor: customSecondaryColor,
      customToolbarColor: customToolbarColor,
      appTypeface: appTypeface,
      readerPaper: readerOptions.paper,
      readerInk: readerOptions.ink,
    );
    final next = List<SavedTheme>.of(_savedThemes);
    final idx = next.indexWhere(
      (t) => t.name.toLowerCase() == name.toLowerCase(),
    );
    if (idx >= 0) {
      next[idx] = entry;
    } else {
      if (next.length >= _maxSavedThemes) return false;
      next.add(entry);
    }
    await _persistSavedThemes(next);
    return true;
  }

  Future<void> applySavedTheme(SavedTheme theme) async {
    await update(
      palette: theme.palette,
      pluginThemeKey: theme.pluginThemeKey,
      trueBlackMode: theme.trueBlackMode,
      customPrimaryColor: theme.customPrimaryColor,
      clearCustomPrimary: theme.customPrimaryColor == null,
      customSecondaryColor: theme.customSecondaryColor,
      clearCustomSecondary: theme.customSecondaryColor == null,
      customToolbarColor: theme.customToolbarColor,
      clearCustomToolbar: theme.customToolbarColor == null,
      appTypeface: theme.appTypeface,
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
    final key = name.toLowerCase();
    final next = _savedThemes
        .where((t) => t.name.toLowerCase() != key)
        .toList();
    if (next.length != _savedThemes.length) await _persistSavedThemes(next);
  }

  Future<void> clearSavedThemes() async {
    if (_savedThemes.isEmpty) return;
    await _persistSavedThemes(const []);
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
    final String? parsedPlugin;
    final bool parsedTrueBlack;
    final int? parsedPrimary;
    final int? parsedSecondary;
    final int? parsedToolbar;
    final AppTypeface parsedFace;
    final int? parsedPaper;
    final int? parsedInk;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return false;
    }
    if (decoded is! Map<String, Object?>) return false;
    if (decoded['v'] != 1) return false;
    final bundle = decoded['themes'];
    if (bundle != null) {
      if (bundle is! List ||
          bundle.isEmpty ||
          bundle.length > _maxSavedThemes) {
        return false;
      }
      final merged = List<SavedTheme>.from(_savedThemes);
      for (final item in bundle) {
        final entry = SavedTheme.tryParse(item);
        if (entry == null) return false;
        final idx = merged.indexWhere(
          (t) => t.name.toLowerCase() == entry.name.toLowerCase(),
        );
        if (idx >= 0) {
          merged[idx] = entry;
        } else {
          if (merged.length >= _maxSavedThemes) return false;
          merged.add(entry);
        }
      }
      // Let the caller distinguish storage failures from malformed input.
      await _persistSavedThemes(merged);
      return true;
    }
    try {
      final paletteName = decoded['palette'];
      if (paletteName is! String) return false;
      parsedPalette = Palette.values.byName(paletteName);
      parsedPlugin = _pluginIdentity(decoded['pluginThemeKey']);
      if (decoded['pluginThemeKey'] != null &&
          (parsedPlugin == null || parsedPalette != Palette.system)) {
        return false;
      }
      final rawTrueBlack = decoded['trueBlackMode'];
      if (rawTrueBlack != null && rawTrueBlack is! bool) return false;
      parsedTrueBlack = rawTrueBlack == true;
      parsedPrimary = parseColor(decoded['customPrimaryColor']);
      parsedSecondary = parseColor(decoded['customSecondaryColor']);
      parsedToolbar = parseColor(decoded['customToolbarColor']);
      final face = decoded['appTypeface'] ?? AppTypeface.roboto.name;
      if (face is! String) return false;
      parsedFace = AppTypeface.values.byName(face);
      parsedPaper = parseColor(decoded['readerPaper']);
      parsedInk = parseColor(decoded['readerInk']);
    } catch (_) {
      return false;
    }

    await update(
      palette: parsedPalette,
      pluginThemeKey: parsedPlugin,
      trueBlackMode: parsedTrueBlack,
      customPrimaryColor: parsedPrimary,
      clearCustomPrimary: parsedPrimary == null,
      customSecondaryColor: parsedSecondary,
      clearCustomSecondary: parsedSecondary == null,
      customToolbarColor: parsedToolbar,
      clearCustomToolbar: parsedToolbar == null,
      appTypeface: parsedFace,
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
  Widget wakeControl(BuildContext context, {EdgeInsetsGeometry? padding}) {
    final labels = context.l10n;
    final hint = switch (DisplayRequest.support) {
      ScreenWakeSupport.available => null,
      ScreenWakeSupport.insecure => labels.readerWakeSecure,
      ScreenWakeSupport.unsupported => labels.readerWakeUnsupported,
    };
    return SwitchListTile.adaptive(
      contentPadding: padding,
      title: Text(labels.keepScreenOn),
      subtitle: hint == null ? null : Text(hint),
      value: hint == null && keepScreenOn,
      onChanged: hint == null
          ? (value) =>
                savePreference(context, () => update(keepScreenOn: value))
          : null,
    );
  }

  List<Widget> displayControls(
    BuildContext context, {
    EdgeInsetsGeometry? padding,
  }) {
    final labels = context.l10n;
    Widget toggle(
      String label,
      bool value,
      Future<void> Function(bool) change,
    ) => SwitchListTile.adaptive(
      contentPadding: padding,
      title: Text(label),
      value: value,
      onChanged: (value) => savePreference(context, () => change(value)),
    );
    return [
      toggle(labels.showPageNumber, showPageNumber, (value) {
        return update(showPageNumber: value);
      }),
      toggle(labels.showCurrentTime, showCurrentTime, (value) {
        return update(showCurrentTime: value);
      }),
      wakeControl(context, padding: padding),
      SwitchListTile.adaptive(
        contentPadding: padding,
        title: Text(labels.optionsPreloadNextChapter),
        subtitle: Text(labels.optionsPreloadNextChapterHint),
        value: preloadNextChapter,
        onChanged: (value) =>
            savePreference(context, () => update(preloadNextChapter: value)),
      ),
      if (supportsValidatedWifi && preloadNextChapter)
        SwitchListTile.adaptive(
          contentPadding: padding,
          title: Text(labels.readerWifiPreload),
          subtitle: Text(labels.readerWifiPreloadHint),
          value: preloadOnWifi,
          onChanged: (value) =>
              savePreference(context, () => update(preloadOnWifi: value)),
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
    fontFamily:
        fonts?.active?.family ??
        (serif
            ? serifReaderFamily
            : appTypeface == AppTypeface.roboto
            ? null
            : sansReaderFamily),
    fontFamilyFallback: ReaderDesign.proseFallback,
    fontSize: size,
    height: (size * leading).round() / size,
    fontWeight: FontWeight(readerOptions.weight),
    letterSpacing: readerOptions.letterSpacingPx,
  );
}
