import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

enum Section {
  foundations,
  primitives,
  components,
  features,
  states;

  String label(AppStrings s) => switch (this) {
    Section.foundations => s.playgroundFoundations,
    Section.primitives => s.playgroundPrimitives,
    Section.components => s.playgroundComponents,
    Section.features => s.playgroundFeatures,
    Section.states => s.playgroundStates,
  };
}

enum Story {
  colors('colors', Section.foundations),
  typography('typography', Section.foundations),
  spacing('spacing', Section.foundations),
  shapes('shapes', Section.foundations),
  motion('motion', Section.foundations),
  elevation('elevation', Section.foundations),
  buttons('buttons', Section.primitives),
  fields('fields', Section.primitives),
  icons('icons', Section.primitives),
  switches('switches', Section.primitives),
  checkboxes('checkboxes', Section.primitives),
  sliders('sliders', Section.primitives),
  bookCard('book-card', Section.components),
  chapterRow('chapter-row', Section.components),
  dialog('dialog', Section.components),
  sheet('sheet', Section.components),
  navigation('navigation', Section.components),
  search('search', Section.components),
  emptyPanel('empty-panel', Section.components),
  library('library', Section.features),
  reader('reader', Section.features),
  bookDetails('book-details', Section.features),
  downloads('downloads', Section.features),
  sources('sources', Section.features),
  translation('translation', Section.features),
  speech('speech', Section.features),
  community('community', Section.features),
  settings('settings', Section.features),
  states('states', Section.states);

  const Story(this.id, this.section);

  final String id;
  final Section section;

  String label(AppStrings s) => switch (this) {
    Story.colors => s.playgroundColors,
    Story.typography => s.playgroundTypography,
    Story.spacing => s.playgroundSpacing,
    Story.shapes => s.playgroundShapes,
    Story.motion => s.playgroundMotion,
    Story.elevation => s.playgroundElevation,
    Story.buttons => s.playgroundButtons,
    Story.fields => s.playgroundFields,
    Story.icons => s.playgroundIcons,
    Story.switches => s.playgroundSwitches,
    Story.checkboxes => s.playgroundCheckboxes,
    Story.sliders => s.playgroundSliders,
    Story.bookCard => s.playgroundBookCard,
    Story.chapterRow => s.playgroundChapterRow,
    Story.dialog => s.playgroundDialog,
    Story.sheet => s.playgroundSheet,
    Story.navigation => s.playgroundNavigation,
    Story.search => s.playgroundSearch,
    Story.emptyPanel => s.playgroundEmptyPanel,
    Story.library => s.library,
    Story.reader => s.reader,
    Story.bookDetails => s.playgroundBookDetails,
    Story.downloads => s.downloads,
    Story.sources => s.sources,
    Story.translation => s.translation,
    Story.speech => s.playgroundSpeech,
    Story.community => s.community,
    Story.settings => s.settings,
    Story.states => s.playgroundStates,
  };
}

enum Scene {
  loading,
  empty,
  error,
  offline,
  partial,
  success;

  String label(AppStrings s) => switch (this) {
    Scene.loading => s.loading,
    Scene.empty => s.playgroundEmpty,
    Scene.error => s.error,
    Scene.offline => s.playgroundOffline,
    Scene.partial => s.playgroundPartial,
    Scene.success => s.playgroundSuccess,
  };
}

enum Appearance {
  light,
  dark,
  ink;

  String label(AppStrings s) => switch (this) {
    Appearance.light => s.playgroundLight,
    Appearance.dark => s.dark,
    Appearance.ink => s.playgroundInk,
  };
}

/// A shareable description of the display settings, never of typed content.
class Preview {
  const Preview({
    this.story = Story.library,
    this.locale = 'en',
    this.appearance = Appearance.light,
    this.direction,
    this.scale = 1,
    this.size = const Size(390, 780),
    this.longText = false,
    this.scene = Scene.success,
  });

  final Story story;
  final String locale;
  final Appearance appearance;
  final TextDirection? direction;
  final double scale;
  final Size size;
  final bool longText;
  final Scene scene;

  String title(AppStrings s) =>
      longText ? s.playgroundLongTitle : s.playgroundSampleTitle;
  String prose(AppStrings s) =>
      List.filled(longText ? 7 : 2, s.playgroundSampleProse).join('\n\n');

  factory Preview.launch(Uri browser, String define) =>
      Preview.fromUri(switch (define) {
        '' => browser,
        _ when define.contains('=') => Uri(query: define),
        _ => Uri(queryParameters: {'story': define}),
      });

  factory Preview.fromUri(Uri uri) {
    final query = uri.queryParameters;
    double number(String key, double fallback, double min, double max) {
      final value = double.tryParse(query[key] ?? '');
      if (value == null || !value.isFinite) return fallback;
      return value.clamp(min, max).toDouble();
    }

    const defaults = Preview();
    return Preview(
      story: Story.values.firstWhere(
        (story) => story.id == query['story'],
        orElse: () => defaults.story,
      ),
      locale:
          AppStrings.localeFor(query['lang'] ?? '')?.toLanguageTag() ??
          defaults.locale,
      appearance: Appearance.values.firstWhere(
        (appearance) => appearance.name == query['theme'],
        orElse: () => defaults.appearance,
      ),
      direction: switch (query['dir']) {
        'rtl' => TextDirection.rtl,
        'ltr' => TextDirection.ltr,
        _ => null,
      },
      size: Size(
        number('width', defaults.size.width, 320, 1440),
        number('height', defaults.size.height, 320, 1440),
      ),
      scale: number('scale', defaults.scale, 1, 2),
      longText: query['long'] == 'true',
      scene: Scene.values.firstWhere(
        (scene) => scene.name == query['state'],
        orElse: () => defaults.scene,
      ),
    );
  }

  Uri get uri => Uri(
    queryParameters: {
      'story': story.id,
      'lang': locale,
      'theme': appearance.name,
      if (direction != null) 'dir': direction!.name,
      'width': size.width.toString(),
      'height': size.height.toString(),
      'scale': scale.toString(),
      'long': longText.toString(),
      'state': scene.name,
    },
  );

  Preview copyWith({
    Story? story,
    String? locale,
    Appearance? appearance,
    TextDirection? direction,
    bool automaticDirection = false,
    double? scale,
    Size? size,
    bool? longText,
    Scene? scene,
  }) => Preview(
    story: story ?? this.story,
    locale: locale ?? this.locale,
    appearance: appearance ?? this.appearance,
    direction: automaticDirection ? null : direction ?? this.direction,
    scale: scale ?? this.scale,
    size: size ?? this.size,
    longText: longText ?? this.longText,
    scene: scene ?? this.scene,
  );
}
