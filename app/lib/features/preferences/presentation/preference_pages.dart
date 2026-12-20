import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../reader/presentation/reader_navigation_controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/domain/library.dart';
import '../../downloads/download_services.dart';
import '../../sources/presentation/source_visibility_tile.dart';
import '../../security/presentation/security_controls.dart';
import '../../library/presentation/collections_sheet.dart';
import 'library_display.dart';
import 'reader_controls.dart';

/// Build inside each route so changing language, theme or preferences also
/// refreshes pages already in the navigation stack.
Future<void> openPreferencePage(
  BuildContext context,
  ReadingPreferences settings, {
  required String Function(AppStrings) title,
  required List<Widget> Function(BuildContext) content,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (context) => Scaffold(
      appBar: AppBar(
        title: Text(
          title(context.l10n),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: settings,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  Space.xl,
                ),
                children: content(context),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> showAppearancePreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.appearance,
  content: (context) {
    final strings = context.l10n;
    return [
      SectionHeader(strings.theme),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: AppearanceChoices(
          value: settings.palette,
          onChanged: (value) => settings.update(palette: value),
        ),
      ),
      const SizedBox(height: Space.lg),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.language_rounded,
            title: strings.appLanguage,
            subtitle: strings.languageName(settings.languageTag),
            onTap: () => showLanguagePicker(
              context,
              selected: settings.languageTag,
              onSelected: (tag) => savePreference(
                context,
                () => settings.update(languageTag: tag),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsNovelInfo),
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.optionsHideBackdrop),
            subtitle: Text(strings.optionsHideBackdropHint),
            value: settings.hideNovelBackdrop,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(hideNovelBackdrop: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsUseFloatingReadButton),
            subtitle: Text(strings.optionsUseFloatingReadButtonHint),
            value: settings.novelInfoFab,
            onChanged: (v) =>
                savePreference(context, () => settings.update(novelInfoFab: v)),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsRelativeTimestamps),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: SegmentedButton<RelativeTimeMode>(
          segments: [
            ButtonSegment(
              value: RelativeTimeMode.off,
              label: Text(strings.optionsRelativeTimeOff),
            ),
            ButtonSegment(
              value: RelativeTimeMode.short,
              label: Text(strings.optionsRelativeTimeShort),
            ),
            ButtonSegment(
              value: RelativeTimeMode.long,
              label: Text(strings.optionsRelativeTimeLong),
            ),
          ],
          selected: {settings.relativeTime},
          onSelectionChanged: (selection) => savePreference(
            context,
            () => settings.update(relativeTime: selection.first),
          ),
        ),
      ),
    ];
  },
);

Future<void> showPerformancePreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.optionsPerformance,
  content: (context) {
    final strings = context.l10n;
    String qualityLabel(ThumbnailQuality q) => switch (q) {
      ThumbnailQuality.low => strings.optionsThumbnailLow,
      ThumbnailQuality.medium => strings.optionsThumbnailMedium,
      ThumbnailQuality.high => strings.optionsThumbnailHigh,
      ThumbnailQuality.ultra => strings.optionsThumbnailUltra,
    };
    return [
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.optionsMaxPerformance),
            subtitle: Text(strings.optionsMaxPerformanceHint),
            value: settings.maxPerformanceMode,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(maxPerformanceMode: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsDisableHaptics),
            subtitle: Text(strings.optionsDisableHapticsHint),
            value: settings.disableHapticFeedback,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(disableHapticFeedback: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsDisableLoadingAnimations),
            subtitle: Text(strings.optionsDisableLoadingAnimationsHint),
            value: settings.disableLoadingAnimations,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(disableLoadingAnimations: v),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsThumbnailQuality),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.xs,
        ),
        child: Text(
          strings.optionsThumbnailQualityHint,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
      SettingsGroup(
        children: [
          for (final quality in ThumbnailQuality.values)
            ListTile(
              title: Text(qualityLabel(quality)),
              trailing: settings.thumbnailQuality == quality
                  ? Icon(
                      Icons.check_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              selected: settings.thumbnailQuality == quality,
              onTap: () => savePreference(
                context,
                () => settings.update(thumbnailQuality: quality),
              ),
            ),
        ],
      ),
    ];
  },
);

Future<void> showReaderPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.reader,
  content: (context) {
    final strings = context.l10n;
    return [
      Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: settings.typeControls,
      ),
      const SizedBox(height: Space.sm),
      SectionHeader(strings.displaySettings),
      SettingsGroup(children: settings.displayControls(context)),
      const SizedBox(height: Space.lg),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: ReaderNavigationControls(settings: settings),
      ),
    ];
  },
);

Future<void> showLibraryPreferences(
  BuildContext context,
  ReadingPreferences settings,
  LibraryRepository library,
  VoidCallback onChanged,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.library,
  content: (context) {
    final strings = context.l10n;
    return [
      SectionHeader(strings.layout),
      SettingsGroup(
        children: [
          LibraryDisplayControls(
            layout: settings.layout,
            columns: settings.columns,
            onLayoutChanged: (v) =>
                savePreference(context, () => settings.update(layout: v)),
            onColumnsChanged: (v) =>
                savePreference(context, () => settings.update(columns: v)),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.category_outlined,
            title: strings.categories,
            onTap: () async {
              await sheet<Collection>(
                context,
                CollectionsSheet(library: library),
              );
              if (context.mounted) onChanged();
            },
          ),
        ],
      ),
    ];
  },
);

Future<void> showPrivacyPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.securityPrivacy,
  content: (context) {
    final strings = context.l10n;
    return [
      const SecurityControls(),
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.incognitoMode),
            subtitle: Text(strings.incognitoSummary),
            value: settings.incognito,
            onChanged: (v) =>
                savePreference(context, () => settings.update(incognito: v)),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.readingStatistics),
            subtitle: Text(strings.readerStatisticsHint),
            value: settings.trackReading,
            onChanged: (v) =>
                savePreference(context, () => settings.update(trackReading: v)),
          ),
          if (context
                  .getInheritedWidgetOfExactType<DownloadScope>()
                  ?.downloads
                  .registry
              case final registry?)
            SourceVisibilityTile(registry: registry),
        ],
      ),
    ];
  },
);
