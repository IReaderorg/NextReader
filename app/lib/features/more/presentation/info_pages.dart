import 'dart:async';

import 'package:flutter/foundation.dart'
    show
        ValueListenable,
        defaultTargetPlatform,
        kIsWeb,
        kProfileMode,
        kReleaseMode;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../security/security_controller.dart' show SecurityScope;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/project_links.dart';
import '../app_updates.dart';

part 'app_update_tile.dart';
part 'app_update_notice.dart';
part 'app_update_review.dart';

/// Full IReader-style About screen with version details, Changelog, Help/FAQ,
/// and Open-Source Licenses.
class AboutPage extends StatefulWidget {
  const AboutPage({
    super.key,
    this.updates = appUpdates,
    this.installer = appInstaller,
  });

  final AppUpdates updates;
  final AppInstaller installer;

  static const appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '1.0.3',
  );
  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static const _buildTime = String.fromEnvironment('BUILD_TIME');
  String appVersion = AboutPage.appVersion;

  @override
  void initState() {
    super.initState();
    unawaited(_readVersion());
  }

  Future<void> _readVersion() async {
    try {
      final version = await widget.installer.installedVersion(
        AboutPage.appVersion,
      );
      if (mounted && version != appVersion) {
        setState(() => appVersion = version);
      }
    } on ReleaseIssue {
      // Keep build information available. A check still requires a known version.
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final buildType = kReleaseMode
        ? s.optionsBuildRelease
        : kProfileMode
        ? s.optionsBuildProfile
        : s.optionsBuildDebug;
    final platformName = kIsWeb ? 'Web' : defaultTargetPlatform.name;
    final versionDetails = [
      '${s.appHomeTitle} v$appVersion ($buildType · $platformName)',
      if (_buildTime.isNotEmpty) s.aboutBuildTime(_buildTime),
    ].join('\n');
    return Scaffold(
      appBar: AppBar(title: Text(s.optionsAbout)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                Card.filled(
                  color: colors.surfaceContainerLow,
                  margin: EdgeInsets.zero,
                  shape: const RoundedRectangleBorder(borderRadius: Space.card),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.xl),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: const BrandMark(size: 64)),
                        const SizedBox(height: Space.md),
                        Text(
                          s.appHomeTitle,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          s.optionsVersion(appVersion),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        Text(
                          s.optionsDescription,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: Space.md),
                        const Divider(height: 1),
                        const SizedBox(height: Space.sm),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${s.optionsBuildType}: $buildType',
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    s.optionsRelease(appVersion),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (_buildTime.isNotEmpty)
                                    Text(
                                      s.aboutBuildTime(_buildTime),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                ],
                              ),
                            ),
                            IconButton.filledTonal(
                              tooltip: s.optionsCopyVersionInfo,
                              onPressed: () => copyText(
                                context,
                                versionDetails,
                                success: s.optionsVersionCopied,
                              ),
                              icon: const Icon(Icons.copy_rounded),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Space.lg),
                SettingsGroup(
                  children: [
                    _AppUpdateTile(widget.updates, widget.installer),
                    ActionTile(
                      icon: Icons.system_update_alt_rounded,
                      title: s.aboutReleases,
                      subtitle: s.aboutReleasesDetail,
                      onTap: () =>
                          showProjectLink(context, ProjectLink.releases),
                    ),
                    ActionTile(
                      icon: Icons.new_releases_outlined,
                      title: s.optionsChangelog,
                      subtitle: s.optionsChangelogHint,
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const ChangelogPage(),
                        ),
                      ),
                    ),
                    ActionTile(
                      icon: Icons.forum_outlined,
                      title: s.communityDiscord,
                      subtitle: s.aboutInvite,
                      onTap: () =>
                          showProjectLink(context, ProjectLink.discord),
                    ),
                    ActionTile(
                      icon: Icons.star_outline_rounded,
                      title: s.aboutStarProject,
                      subtitle: s.aboutStarHint,
                      onTap: () =>
                          showProjectLink(context, ProjectLink.repository),
                    ),
                    ActionTile(
                      icon: Icons.bug_report_outlined,
                      title: s.aboutIssues,
                      onTap: () => showProjectLink(context, ProjectLink.issues),
                    ),
                    ActionTile(
                      icon: Icons.favorite_border_rounded,
                      title: s.communityDonationLink,
                      subtitle: ProjectLink.donations.url,
                      onTap: () =>
                          showProjectLink(context, ProjectLink.donations),
                    ),
                    ActionTile(
                      icon: Icons.help_outline_rounded,
                      title: s.diagnosticsHelp,
                      subtitle: s.diagnosticsHelpHint,
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(builder: (_) => const HelpPage()),
                      ),
                    ),
                    ActionTile(
                      icon: Icons.description_outlined,
                      title: s.optionsLicenses,
                      subtitle: s.optionsLicensesHint,
                      onTap: () => showLicensePage(
                        context: context,
                        applicationName: s.appHomeTitle,
                        applicationVersion: appVersion,
                        applicationIcon: const BrandMark(size: 48),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ChangelogPage extends StatelessWidget {
  const ChangelogPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final entries = <({String version, String title, List<String> items})>[
      (
        version: AboutPage.appVersion,
        title: s.optionsMigration,
        items: [
          s.optionsLibraryChange,
          s.optionsSourceChange,
          s.optionsHealthChange,
          s.optionsTranslationChange,
          s.optionsSpeechChange,
          s.optionsReadingChange,
          s.optionsBackupChange,
          s.optionsParityChange,
        ],
      ),
    ];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(s.optionsChangelog)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                for (final entry in entries)
                  Material(
                    color: colors.surfaceContainerLow,
                    borderRadius: Space.card,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primaryContainer,
                                  borderRadius: Space.pill,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    s.optionsRelease(entry.version),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: colors.onPrimaryContainer,
                                        ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: Space.sm),
                              Expanded(
                                child: Text(
                                  entry.title,
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: Space.md),
                          for (final item in entry.items)
                            Padding(
                              padding: const EdgeInsets.only(bottom: Space.sm),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsetsDirectional.only(
                                      top: Space.sm,
                                      end: Space.sm,
                                    ),
                                    child: Icon(Icons.circle, size: 5),
                                  ),
                                  Expanded(child: Text(item)),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final topics = <({String question, String answer})>[
      (question: s.optionsAddQuestion, answer: s.optionsAddAnswer),
      (question: s.optionsVerifyQuestion, answer: s.optionsVerifyAnswer),
      (question: s.optionsRestoreQuestion, answer: s.optionsRestoreAnswer),
      (question: s.optionsTranslateQuestion, answer: s.optionsTranslateAnswer),
      (question: s.optionsListenQuestion, answer: s.optionsListenAnswer),
      (question: s.optionsStorageQuestion, answer: s.optionsStorageAnswer),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(s.diagnosticsHelp)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                SettingsGroup(
                  children: [
                    ActionTile(
                      icon: Icons.explore_outlined,
                      title: s.optionsTour,
                      subtitle: s.optionsTourHint,
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const QuickStartTutorialPage(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                SettingsGroup(
                  children: [
                    for (final topic in topics)
                      ExpansionTile(
                        title: Text(topic.question),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          Space.lg,
                          0,
                          Space.lg,
                          Space.md,
                        ),
                        expandedAlignment: AlignmentDirectional.centerStart
                            .resolve(Directionality.of(context)),
                        children: [Text(topic.answer)],
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive 4-step Quick-Start tour accessible from Onboarding and Help & FAQ.
class QuickStartTutorialPage extends StatefulWidget {
  const QuickStartTutorialPage({super.key});

  @override
  State<QuickStartTutorialPage> createState() => _QuickStartTutorialPageState();
}

class _QuickStartTutorialPageState extends State<QuickStartTutorialPage> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final steps =
        <({IconData icon, String title, String summary, List<String> tips})>[
          (
            icon: Icons.auto_stories_rounded,
            title: s.optionsLibraryTitle,
            summary: s.optionsLibrarySummary,
            tips: [s.optionsDisplayTip, s.optionsCategoryTip],
          ),
          (
            icon: Icons.extension_rounded,
            title: s.diagnosticsSources,
            summary: s.sourceInstallIntro,
            tips: [s.optionsTrustTip, s.optionsVerificationTip],
          ),
          (
            icon: Icons.tune_rounded,
            title: s.optionsReaderTitle,
            summary: s.optionsReaderSummary,
            tips: [s.optionsReaderTip, s.optionsGlossaryTip],
          ),
          (
            icon: Icons.headphones_rounded,
            title: s.optionsAudioTitle,
            summary: s.optionsAudioSummary,
            tips: [s.optionsAudioTip, s.optionsBackupTip],
          ),
        ];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final step = steps[_index];
    final isLast = _index == steps.length - 1;

    return Scaffold(
      appBar: AppBar(title: Text(s.optionsGuide)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    key: ValueKey(_index),
                    padding: const EdgeInsets.all(Space.page),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: CircleAvatar(
                            radius: 44,
                            backgroundColor: colors.primaryContainer,
                            child: Icon(
                              step.icon,
                              size: 42,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.lg),
                        Text(
                          s.optionsStep(_index + 1, steps.length),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: Space.xs),
                        Text(
                          step.title,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: Space.sm),
                        Text(
                          step.summary,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: Space.xl),
                        SettingsGroup(
                          children: [
                            for (final tip in step.tips)
                              ListTile(
                                leading: Icon(
                                  Icons.check_circle_outline_rounded,
                                  color: colors.primary,
                                ),
                                title: Text(tip),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.page,
                    Space.sm,
                    Space.page,
                    Space.lg,
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < steps.length; i++)
                            Container(
                              width: i == _index ? 22 : 8,
                              height: 8,
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              decoration: BoxDecoration(
                                borderRadius: Space.pill,
                                color: i == _index
                                    ? colors.primary
                                    : colors.outlineVariant,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.md),
                      OverflowBar(
                        alignment: MainAxisAlignment.spaceBetween,
                        overflowAlignment: OverflowBarAlignment.end,
                        children: [
                          TextButton(
                            onPressed: _index == 0
                                ? null
                                : () => setState(() => _index--),
                            child: Text(s.optionsPrevious),
                          ),
                          FilledButton(
                            onPressed: () {
                              if (isLast) {
                                Navigator.pop(context);
                              } else {
                                setState(() => _index++);
                              }
                            },
                            child: Text(isLast ? s.done : s.next),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
