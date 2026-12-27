import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' as typed;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, compute, kIsWeb;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show Bidi, Intl, NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../design/controls.dart';
import '../design/theme.dart';

part 'catalog.g.dart';
part 'language_picker.dart';
part 'workflow_strings.dart';
part 'listeningFlow_strings.dart';
part 'languageFlow_strings.dart';
part 'libraryCare_strings.dart';
part 'note_index_strings.dart';
part 'bookFlow_strings.dart';
part 'readingFlow_strings.dart';
part 'offline_track_strings.dart';
part 'localIssues_strings.dart';
part 'video_strings.dart';
part 'video_redirect_strings.dart';
part 'player_transport_strings.dart';
part 'offline_caption_strings.dart';
part 'image_reader_strings.dart';
part 'saved_media_strings.dart';
part 'media_backup_strings.dart';
part 'edition_switch_strings.dart';
part 'attachment_strings.dart';
part 'source_account_strings.dart';
part 'provider_online_strings.dart';
part 'subtitle_translation_strings.dart';
part 'source_recovery_strings.dart';
part 'provider_link_strings.dart';
part 'safe_error_strings.dart';
part 'voice_label_strings.dart';
part 'playground_strings.dart';
part 'options_strings.dart';
part 'opds_strings.dart';
part 'readerExtra_strings.dart';
part 'listeningExtra_strings.dart';
part 'translation_tuning_strings.dart';
part 'similarTitles_strings.dart';
part 'similarOnline_strings.dart';
part 'trackingExtra_strings.dart';
part 'cleanup_strings.dart';
part 'artGeneration_strings.dart';
part 'discord_strings.dart';
part 'discordActivity_strings.dart';
part 'aboutExtra_strings.dart';
part 'appUpdate_strings.dart';
part 'speechDiscovery_strings.dart';
part 'studioModels_strings.dart';
part 'translationProviders_strings.dart';
part 'translationModels_strings.dart';
part 'deviceTranslation_strings.dart';
part 'bookExtra_strings.dart';
part 'sourceExtra_strings.dart';
part 'migrationPicker_strings.dart';
part 'suite_strings.dart';
part 'artModels_strings.dart';
part 'leaderboardExtra_strings.dart';
part 'webdav_strings.dart';
part 'storageMaintenance_strings.dart';
part 'networkAdvanced_strings.dart';
part 'libraryClear_strings.dart';
part 'peer_strings.dart';
part 'updater_strings.dart';
part 'personal_strings.dart';
part 'personalRecovery_strings.dart';
part 'providers_strings.dart';
part 'filing_strings.dart';
part 'organize_strings.dart';
part 'librarySchedule_strings.dart';
part 'shared_translation_strings.dart';
part 'autoShare_strings.dart';
part 'activityExtra_strings.dart';
part 'catalog_translation_strings.dart';
part 'backupExtra_strings.dart';
part 'securityExtra_strings.dart';
part 'statsExtra_strings.dart';
part 'appearanceExtra_strings.dart';
part 'referencePalette_strings.dart';
part 'storage_hub_strings.dart';
part 'library_mode_strings.dart';
part 'global_search_strings.dart';
part 'book_strings.dart';
part 'source_hub_strings.dart';
part 'sourceManager_strings.dart';
part 'plugin_strings.dart';
part 'source_install_strings.dart';
part 'source_preference_strings.dart';
part 'source_discover_strings.dart';
part 'repo_release_strings.dart';
part 'source_dependency_strings.dart';
part 'source_relation_strings.dart';
part 'source_health_strings.dart';
part 'book_update_strings.dart';
part 'source_report_strings.dart';
part 'reading_insights_strings.dart';
part 'reading_journey_strings.dart';
part 'readingHours_strings.dart';
part 'diagnostics_strings.dart';
part 'community_strings.dart';
part 'account_password_strings.dart';
part 'shelf_grid_strings.dart';
part 'hallProfile_strings.dart';
part 'profileMedia_strings.dart';
part 'artDetail_strings.dart';
part 'artGallery_strings.dart';
part 'readerTranslation_strings.dart';
part 'chapterLanguage_strings.dart';
part 'readingBreak_strings.dart';
part 'preset_strings.dart';
part 'speechTranslation_strings.dart';
part 'titleShop_strings.dart';
part 'tracking_service_strings.dart';
part 'sync_config_strings.dart';
part 'community_server_strings.dart';
part 'speech_service_strings.dart';
part 'translation_service_strings.dart';
part 'source_comparison_strings.dart';
part 'cloud_sync_strings.dart';
part 'reader_font_strings.dart';
part 'reader_backdrop_strings.dart';
part 'download_strings.dart';
part 'reading_rule_strings.dart';
part 'app_home_strings.dart';
part 'shelf_strings.dart';
part 'category_rule_strings.dart';
part 'categoryOrder_strings.dart';
part 'backup_notice_strings.dart';
part 'backup_strings.dart';
part 'quote_strings.dart';
part 'common_strings.dart';
part 'health_strings.dart';
part 'saved_translation_strings.dart';
part 'review_strings.dart';

extension LocalizedReader on BuildContext {
  AppStrings get l10n => AppStrings.of(this);

  /// Use the first strong character of a name. Numbers and punctuation
  /// alone inherit the interface direction.
  TextDirection labelDirection(String text) {
    final surrounding = Directionality.of(this);
    if (surrounding == TextDirection.rtl) {
      return Bidi.startsWithLtr(text) ? TextDirection.ltr : surrounding;
    }
    return Bidi.startsWithRtl(text) ? TextDirection.rtl : surrounding;
  }
}

final class AppStrings with _Messages {
  const AppStrings._(this.locale, this._values);
  final Locale locale;
  final Map<String, dynamic> _values;

  // intl's RTL test omits explicit bidi controls and newer RTL blocks.
  static final _directionalRuns = RegExp(
    r'[\u0800-\u08ff\u200e\u200f\u202a-\u202e\u2066-\u2069'
    r'\u{10800}-\u{10fff}\u{1e800}-\u{1efff}]',
    unicode: true,
  );

  /// Keep both sides of a hard break together when shaping depends on
  /// directional runs, even if the first strong letter is Latin.
  static bool canSeparateParagraphs(String neighbors) =>
      !Bidi.hasAnyRtl(neighbors) && !_directionalRuns.hasMatch(neighbors);

  static const _english = AppStrings._(Locale('en'), {});
  static const _names = {
    'en': 'English',
    'ar': 'العربية',
    'bn': 'বাংলা',
    'de': 'Deutsch',
    'es': 'Español',
    'fa': 'فارسی',
    'fi': 'Suomi',
    'fil': 'Filipino',
    'fr': 'Français',
    'hi': 'हिन्दी',
    'hr': 'Hrvatski',
    'hu': 'Magyar',
    'id': 'Bahasa Indonesia',
    'it': 'Italiano',
    'ja': '日本語',
    'ko': '한국어',
    'ml': 'മലയാളം',
    'ms': 'Bahasa Melayu',
    'pl': 'Polski',
    'pt': 'Português',
    'ro': 'Română',
    'ru': 'Русский',
    'si': 'සිංහල',
    'sk': 'Slovenčina',
    'th': 'ไทย',
    'tr': 'Türkçe',
    'uk': 'Українська',
    'uz': 'O‘zbekcha',
    'vi': 'Tiếng Việt',
    'zh-CN': '简体中文',
    'zh-TW': '繁體中文',
  };
  static final List<Locale> supportedLocales = List.unmodifiable([
    for (final tag in _names.keys)
      if (tag.startsWith('zh-'))
        Locale('zh', tag.substring(3))
      else
        Locale(tag),
  ]);

  static const delegates = <LocalizationsDelegate<dynamic>>[
    _AppStringsDelegate(),
    ...GlobalMaterialLocalizations.delegates,
  ];

  static AppStrings of(BuildContext context) =>
      Localizations.of<AppStrings>(context, AppStrings) ?? _english;

  /// An empty or unrecognized preference follows the device locale list.
  static Locale? localeFor(String tag) {
    final parts = tag.trim().toLowerCase().split(RegExp('[-_]'));
    final language = parts.first == 'in' ? 'id' : parts.first;
    if (language == 'zh') {
      final traditional =
          parts.contains('hant') ||
          !parts.contains('hans') &&
              parts.any(const {'tw', 'hk', 'mo'}.contains);
      return Locale('zh', traditional ? 'TW' : 'CN');
    }
    return _names.containsKey(language) ? Locale(language) : null;
  }

  static Locale resolve(List<Locale>? preferred, Iterable<Locale> supported) {
    for (final requested in preferred ?? const <Locale>[]) {
      final found = localeFor(requested.toLanguageTag());
      if (found != null && supported.contains(found)) return found;
    }
    return supported.contains(_english.locale) || supported.isEmpty
        ? _english.locale
        : supported.first;
  }

  String languageName(String tag) =>
      _names[localeFor(tag)?.toLanguageTag()] ?? system;

  static final _decimalFormats = <String, NumberFormat>{};

  String formatNumber(int value) {
    final tag = locale.toString();
    final format = _decimalFormats.putIfAbsent(
      tag,
      () => NumberFormat.decimalPattern(tag),
    );
    return format.format(value);
  }

  String readingRate(int wordsPerMinute) =>
      '${formatNumber(wordsPerMinute)} $readingSpeedUnit';

  @visibleForTesting
  static Future<String> Function(String key)? testCatalogLoader;

  static Object? _decodeCatalog(typed.Uint8List bytes) =>
      utf8.decoder.fuse(json.decoder).convert(bytes);

  static Future<Object?> _readCatalog(String key) async {
    final loader = testCatalogLoader;
    if (loader != null) return jsonDecode(await loader(key));
    // Keep UTF-8 conversion and JSON decoding together. Native builds can
    // transfer the finished map without also returning the catalog string.
    final bytes = typed.Uint8List.sublistView(await rootBundle.load(key));
    if (kIsWeb || bytes.length < 50 * 1024) return _decodeCatalog(bytes);
    return compute(
      _decodeCatalog,
      bytes,
      debugLabel: 'Decode interface labels',
    );
  }

  static Future<AppStrings> load(Locale requested) async {
    final selected = localeFor(requested.toLanguageTag());
    if (selected == null || selected == _english.locale) return _english;
    try {
      // Localizations holds the decoded catalog. Avoid retaining a second
      // copy and a bundle future tied to a previous app instance.
      final data = await _readCatalog(
        'assets/l10n/${selected.toLanguageTag()}.json',
      );
      if (data is Map<String, dynamic>) return AppStrings._(selected, data);
    } on FormatException {
      return _english;
    } on FlutterError {
      return _english;
    }
    return _english;
  }

  static final _placeholder = RegExp(r'\{([0-9]+)\}');

  String _fill(String template, List<Object> args) => template.replaceAllMapped(
    _placeholder,
    (match) => args[int.parse(match[1]!)].toString(),
  );

  @override
  String _text(String key, String fallback, [List<Object> args = const []]) {
    final entry = _values[key];
    final template = entry is String ? entry : fallback;
    return args.isEmpty ? template : _fill(template, args);
  }

  @override
  String _plural(String key, int count, Map<String, String> fallback) {
    final entry = _values[key];
    final forms = entry is Map<String, dynamic> ? entry : fallback;
    final template = Intl.plural(
      count,
      locale: identical(forms, fallback) ? 'en' : locale.toString(),
      zero: forms['zero'] as String?,
      one: forms['one'] as String?,
      two: forms['two'] as String?,
      few: forms['few'] as String?,
      many: forms['many'] as String?,
      other: forms['other'] as String,
    );
    return _fill(template, [formatNumber(count)]);
  }
}

final class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();
  @override
  bool isSupported(Locale locale) =>
      AppStrings.localeFor(locale.toLanguageTag()) != null;
  @override
  Future<AppStrings> load(Locale locale) => locale.languageCode == 'en'
      ? SynchronousFuture(AppStrings._english)
      : AppStrings.load(locale);
  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}
