part of 'app_strings.dart';

extension PresetStrings on AppStrings {
  String get presetNovel => _text('preset.novel', 'Novel');
  String get presetNovelDetail =>
      _text('preset.novelDetail', 'Serif type for long stories');
  String get presetManga => _text('preset.manga', 'Manga');
  String get presetMangaDetail =>
      _text('preset.mangaDetail', 'Heavier text for comics');
  String get presetMinimal => _text('preset.minimal', 'Minimal');
  String get presetMinimalDetail =>
      _text('preset.minimalDetail', 'Light type without indents');
  String presetFont(String v0) => _text('preset.font', 'Choose {0}', [v0]);
  String get presetFontHint => _text(
    'preset.fontHint',
    'View saved styles or preview this family in Google Fonts.',
  );
}
