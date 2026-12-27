part of 'app_strings.dart';

extension LibraryModeStrings on AppStrings {
  String get libraryModes => _text('libraryModes.title', 'Library views');
  String get libraryModesEnable =>
      _text('libraryModes.enable', 'Organize by media type');
  String get libraryModesHint => _text(
    'libraryModes.hint',
    'Choose which tabs appear and how titles look in each one. Hiding a tab keeps everything in your library.',
  );
  String get libraryModesDefault =>
      _text('libraryModes.default', 'Open Library on');
  String get libraryModesVisible =>
      _text('libraryModes.visible', 'Visible tabs');
  String get libraryModesCustomize =>
      _text('libraryModes.customize', 'Customize a view');
  String get libraryModesFollow =>
      _text('libraryModes.follow', 'Use the library layout and grid size');
  String get libraryModesUniversal =>
      _text('libraryModes.universal', 'Universal');
  String get libraryModesNovels => _text('libraryModes.novels', 'Novels');
  String get libraryModesManga => _text('libraryModes.manga', 'Manga');
  String get libraryModesMovies => _text('libraryModes.movies', 'Movies');
  String get libraryModesSeries =>
      _text('libraryModes.series', 'Series and anime');
  String get libraryModesAudio => _text('libraryModes.audio', 'Audio');
  String get libraryModesAspect =>
      _text('libraryModes.aspect', 'Artwork shape');
  String get libraryModesAuto =>
      _text('libraryModes.auto', 'Match the media type');
  String get libraryModesPortrait =>
      _text('libraryModes.portrait', 'Portrait (2:3)');
  String get libraryModesSquare => _text('libraryModes.square', 'Square (1:1)');
  String get libraryModesWide => _text('libraryModes.wide', 'Wide (16:9)');
  String get libraryModesMetadata =>
      _text('libraryModes.metadata', 'Show title details');
  String get libraryModesSource =>
      _text('libraryModes.source', 'Show source names');
  String get libraryModesProgress =>
      _text('libraryModes.progress', 'Show progress');
  String get libraryModesNextEpisode =>
      _text('libraryModes.nextEpisode', 'Next episode');
  String libraryModesNext(String title) =>
      _text('libraryModes.next', 'Up next · {0}', [title]);
  String get libraryModesNoMedia =>
      _text('libraryModes.noMedia', 'No saved titles of this type');
}
