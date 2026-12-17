import 'package:flutter/foundation.dart';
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
        child: ReaderTypeControls(
          serif: settings.serif,
          size: settings.size,
          leading: settings.leading,
          prose: settings.prose,
          onChanged: settings.update,
        ),
      ),
      const SizedBox(height: Space.sm),
      SectionHeader(strings.displaySettings),
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.showPageNumber),
            value: settings.showPageNumber,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(showPageNumber: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.showCurrentTime),
            value: settings.showCurrentTime,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(showCurrentTime: v),
            ),
          ),
          if (!kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.windows))
            SwitchListTile.adaptive(
              title: Text(strings.keepScreenOn),
              value: settings.keepScreenOn,
              onChanged: (v) => savePreference(
                context,
                () => settings.update(keepScreenOn: v),
              ),
            ),
        ],
      ),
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
            subtitle: const Text(
              'Record reading and listening time on this device. Turning this off keeps your existing statistics.',
            ),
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
