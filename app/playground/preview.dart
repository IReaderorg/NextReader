import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import 'books.dart';
import 'catalog.dart';
import 'controls.dart';
import 'downloads.dart';
import 'services.dart';

ThemeData previewTheme(Preview sample, {bool stationary = false}) {
  final theme = ReaderDesign.theme(
    sample.appearance == Appearance.ink ? Palette.ink : Palette.system,
    sample.appearance == Appearance.dark ? Brightness.dark : Brightness.light,
  );
  if (!stationary) return theme;
  const fallback = ['PlaygroundArabic'];
  return theme.copyWith(
    textTheme: theme.textTheme.apply(fontFamilyFallback: fallback),
    primaryTextTheme: theme.primaryTextTheme.apply(
      fontFamilyFallback: fallback,
    ),
    appBarTheme: theme.appBarTheme.copyWith(
      titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
        fontFamilyFallback: fallback,
      ),
    ),
  );
}

/// An independent navigator keeps dialogs, sheets and their inherited settings
/// inside the chosen viewport. A different preview key drops all transient data.
class StoryView extends StatefulWidget {
  const StoryView({super.key, required this.sample, this.stationary = false});
  final Preview sample;
  final bool stationary;

  @override
  State<StoryView> createState() => _StoryViewState();
}

class _StoryViewState extends State<StoryView> {
  final settings = ReadingPreferences(null);

  @override
  void dispose() {
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sample = widget.sample;
    final ink = sample.appearance == Appearance.ink;
    return ReadingScope(
      preferences: settings,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        initialRoute: Navigator.defaultRouteName,
        locale: AppStrings.localeFor(sample.locale),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        localeListResolutionCallback: AppStrings.resolve,
        theme: previewTheme(sample, stationary: widget.stationary),
        themeAnimationDuration: ink || widget.stationary
            ? Duration.zero
            : kThemeAnimationDuration,
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: sample.size,
            textScaler: TextScaler.linear(sample.scale),
            disableAnimations: ink || MediaQuery.disableAnimationsOf(context),
          ),
          child: Directionality(
            textDirection: sample.direction ?? Directionality.of(context),
            child: KeyedSubtree(
              key: const Key('preview-surface'),
              child: sample.story == Story.downloads
                  ? DownloadFixture(sample: sample, child: navigator!)
                  : navigator!,
            ),
          ),
        ),
        home: _story(sample),
      ),
    );
  }

  Widget _story(Preview sample) {
    if (sample.story == Story.downloads) return const DownloadsPage();
    return Scaffold(
      body: SafeArea(
        child: switch (sample.story) {
          Story.bookCard || Story.library => LibraryExample(sample: sample),
          Story.chapterRow ||
          Story.bookDetails => ChapterExample(sample: sample),
          Story.reader => ReaderExample(sample: sample, settings: settings),
          Story.settings => AppearanceExample(settings: settings),
          Story.navigation => const NavigationExample(),
          Story.speech => SpeechExample(sample: sample),
          Story.sources => SourcesExample(sample: sample),
          Story.translation => const TranslationExample(),
          Story.community => const CommunityExample(),
          Story.states || Story.emptyPanel => StateExample(sample: sample),
          _ => ControlExample(sample: sample, settings: settings),
        },
      ),
    );
  }
}
