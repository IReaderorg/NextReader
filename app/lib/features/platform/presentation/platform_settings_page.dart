import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../platform_services.dart';

Future<void> showPlatformSettingsPage(
  BuildContext context, {
  PlatformSettingsStore? store,
  ValueChanged<AppDeepLink>? onDeepLink,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => PlatformSettingsPage(
      store: store ?? platformSettingsStore,
      onDeepLink: onDeepLink,
    ),
  ),
);

/// Unified OS Notification Settings, Mobile Background Download Scheduling,
/// OS Deep Links, Desktop Multi-Window, and Biometric Hardware Enrollment UI.
class PlatformSettingsPage extends StatefulWidget {
  const PlatformSettingsPage({super.key, required this.store, this.onDeepLink});

  final PlatformSettingsStore store;
  final ValueChanged<AppDeepLink>? onDeepLink;

  @override
  State<PlatformSettingsPage> createState() => _PlatformSettingsPageState();
}

class _PlatformSettingsPageState extends State<PlatformSettingsPage> {
  final _deepLinkCtrl = TextEditingController(text: 'nextreader://book/1');
  PlatformAutomationSettings _settings = const PlatformAutomationSettings();
  bool _loading = true;
  AppDeepLink? _deepLinkPreview;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _deepLinkCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await widget.store.load();
    if (!mounted) return;
    setState(() {
      _settings = loaded;
      _loading = false;
    });
  }

  Future<void> _save(PlatformAutomationSettings next) async {
    await widget.store.save(next);
    await platformNotificationBridge.syncSchedule(next);
    if (!mounted) return;
    setState(() => _settings = next);
  }

  void _handleTestDeepLink() {
    final parsed = deepLinkChannel.dispatchRaw(_deepLinkCtrl.text);
    if (parsed.kind == DeepLinkKind.oauthCallback) _deepLinkCtrl.clear();
    setState(() => _deepLinkPreview = parsed);
    if (parsed.isValid && parsed.kind != DeepLinkKind.oauthCallback) {
      widget.onDeepLink?.call(parsed);
    }
    notify(context, _destination(context.l10n, parsed));
  }

  String _destination(AppStrings strings, AppDeepLink link) =>
      switch (link.kind) {
        DeepLinkKind.book => strings.cloudLinkBook(link.bookId!),
        DeepLinkKind.reader => strings.cloudLinkReader(
          link.bookId!,
          (link.chapterIndex ?? 0) + 1,
        ),
        DeepLinkKind.addRepository => strings.cloudLinkRepo(link.repoUrl!.host),
        DeepLinkKind.settings => strings.settings,
        DeepLinkKind.community => strings.community,
        DeepLinkKind.oauthCallback => strings.cloudLegacyLink,
        DeepLinkKind.unknown => strings.cloudLinkInvalid,
      };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    String hour(int value) => TimeOfDay(hour: value, minute: 0).format(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final security = SecurityScope.maybeOf(context);
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return Scaffold(
      appBar: AppBar(title: Text(s.storageHubPlatform)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      Space.sm,
                      Space.lg,
                      Space.xl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.lg,
                            vertical: Space.sm,
                          ),
                          child: Text(
                            s.optionsPreferencesNotice,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        SectionHeader(
                          s.optionsNotificationSettings,
                          icon: Icons.notifications_active_outlined,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: Text(s.optionsProgress),
                              subtitle: Text(s.optionsProgressHint),
                              value: _settings.downloadProgressNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(
                                  downloadProgressNotifications: v,
                                ),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsComplete),
                              subtitle: Text(s.optionsCompleteHint),
                              value: _settings.downloadCompleteNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(
                                  downloadCompleteNotifications: v,
                                ),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsPlayback),
                              subtitle: Text(s.optionsPlaybackHint),
                              value: _settings.ttsMediaNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(ttsMediaNotifications: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsNewChapter),
                              subtitle: Text(s.optionsNewChapterHint),
                              value: _settings.chapterUpdateAlerts,
                              onChanged: (v) => _save(
                                _settings.copyWith(chapterUpdateAlerts: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(
                                s.optionsQuiet(
                                  hour(_settings.quietStartHour),
                                  hour(_settings.quietEndHour),
                                ),
                              ),
                              subtitle: Text(s.optionsQuietHint),
                              value: _settings.quietHoursEnabled,
                              onChanged: (v) => _save(
                                _settings.copyWith(quietHoursEnabled: v),
                              ),
                            ),
                            if (isAndroid)
                              ActionTile(
                                icon: Icons.settings_applications_outlined,
                                title: s.optionsAndroid,
                                subtitle: s.optionsAndroidHint,
                                onTap: () async {
                                  final ok = await platformNotificationBridge
                                      .openOsNotificationSettings();
                                  if (!ok && context.mounted) {
                                    notify(context, s.optionsAndroidFallback);
                                  }
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          s.optionsBackground,
                          icon: Icons.schedule_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: Text(s.optionsSchedule),
                              subtitle: Text(s.optionsScheduleHint),
                              value: _settings.backgroundDownloadScheduling,
                              onChanged: (v) => _save(
                                _settings.copyWith(
                                  backgroundDownloadScheduling: v,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                Space.lg,
                                Space.xs,
                                Space.lg,
                                Space.sm,
                              ),
                              child: Wrap(
                                spacing: Space.xs,
                                runSpacing: Space.xs,
                                children: [
                                  for (final hours in const [0, 6, 12, 24, 72])
                                    ChoiceChip(
                                      label: Text(
                                        hours == 0
                                            ? s.optionsManual
                                            : s.optionsInterval(hours),
                                      ),
                                      selected:
                                          _settings
                                              .backgroundUpdateIntervalHours ==
                                          hours,
                                      onSelected: (_) => _save(
                                        _settings.copyWith(
                                          backgroundUpdateIntervalHours: hours,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsWifi),
                              value: _settings.wifiOnlyDownloads,
                              onChanged: (v) => _save(
                                _settings.copyWith(wifiOnlyDownloads: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsCharging),
                              value: _settings.chargingOnlyBackground,
                              onChanged: (v) => _save(
                                _settings.copyWith(chargingOnlyBackground: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsBattery),
                              value: _settings.pauseOnLowBattery,
                              onChanged: (v) => _save(
                                _settings.copyWith(pauseOnLowBattery: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: Text(s.optionsResume),
                              subtitle: Text(s.optionsResumeHint),
                              value: _settings.resumeTasksOnForeground,
                              onChanged: (v) => _save(
                                _settings.copyWith(resumeTasksOnForeground: v),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          s.optionsDesktop,
                          icon: Icons.window_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: Text(s.optionsNewWindow),
                              subtitle: Text(
                                multiWindowOpener.supported
                                    ? s.optionsNewWindowHint
                                    : s.optionsNewWindowMissing,
                              ),
                              value: _settings.openBooksInNewWindow,
                              onChanged: (v) => _save(
                                _settings.copyWith(openBooksInNewWindow: v),
                              ),
                            ),
                            if (security != null)
                              FutureBuilder<bool>(
                                future: security.deviceAvailable,
                                builder: (context, snapshot) {
                                  final String status;
                                  if (snapshot.connectionState !=
                                      ConnectionState.done) {
                                    status = s.loading;
                                  } else if (snapshot.data != true) {
                                    status = s.optionsUnlockMissing;
                                  } else {
                                    status = security.profile.deviceUnlock
                                        ? s.optionsUnlockOn
                                        : s.optionsUnlockOff;
                                  }
                                  return ListTile(
                                    leading: const Icon(Icons.fingerprint),
                                    title: Text(s.optionsUnlock),
                                    subtitle: Text(status),
                                  );
                                },
                              )
                            else
                              ListTile(
                                leading: const Icon(Icons.fingerprint),
                                title: Text(s.optionsUnlock),
                                subtitle: Text(s.optionsUnlockUnknown),
                              ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          s.cloudLinkTitle,
                          icon: Icons.link_rounded,
                        ),
                        Material(
                          color: colors.surfaceContainerLow,
                          borderRadius: Space.card,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  s.cloudLinkHint,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: Space.md),
                                LayoutBuilder(
                                  builder: (context, constraints) {
                                    final input = TextField(
                                      key: const ValueKey('deeplink-input'),
                                      controller: _deepLinkCtrl,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      textDirection: TextDirection.ltr,
                                      decoration: InputDecoration(
                                        labelText: s.cloudLinkInput,
                                        isDense: true,
                                      ),
                                    );
                                    final dispatch = FilledButton.tonal(
                                      onPressed: _handleTestDeepLink,
                                      child: Text(s.cloudDispatch),
                                    );
                                    if (constraints.maxWidth <
                                        MediaQuery.textScalerOf(context)
                                            .scale(360)) {
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          input,
                                          const SizedBox(height: Space.sm),
                                          dispatch,
                                        ],
                                      );
                                    }
                                    return Row(
                                      children: [
                                        Expanded(child: input),
                                        const SizedBox(width: Space.sm),
                                        dispatch,
                                      ],
                                    );
                                  },
                                ),
                                if (_deepLinkPreview != null) ...[
                                  const SizedBox(height: Space.sm),
                                  Text(
                                    _destination(s, _deepLinkPreview!),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(color: colors.primary),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
