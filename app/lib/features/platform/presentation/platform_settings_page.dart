import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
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
  String? _deepLinkPreview;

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
    setState(() => _deepLinkPreview = parsed.summary);
    if (parsed.isValid) {
      widget.onDeepLink?.call(parsed);
      notify(context, 'Deep link parsed: ${parsed.summary}');
    } else {
      notify(context, 'Enter a valid nextreader:// or ?book= link.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final security = SecurityScope.maybeOf(context);
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return Scaffold(
      appBar: AppBar(title: const Text('Notifications & Platform')),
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
                        const SectionHeader(
                          'OS Notification Settings',
                          icon: Icons.notifications_active_outlined,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: const Text(
                                'Download progress notifications',
                              ),
                              subtitle: const Text(
                                'Show ongoing chapter download progress in the OS tray',
                              ),
                              value: _settings.downloadProgressNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(
                                  downloadProgressNotifications: v,
                                ),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('Download complete alerts'),
                              subtitle: const Text(
                                'Notify when queued offline chapters finish downloading',
                              ),
                              value: _settings.downloadCompleteNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(
                                  downloadCompleteNotifications: v,
                                ),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('TTS media & headset controls'),
                              subtitle: const Text(
                                'Expose foreground MediaSession notification and headset play/skip controls',
                              ),
                              value: _settings.ttsMediaNotifications,
                              onChanged: (v) => _save(
                                _settings.copyWith(ttsMediaNotifications: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('New chapter update alerts'),
                              subtitle: const Text(
                                'Notify when scheduled background checks find new chapters',
                              ),
                              value: _settings.chapterUpdateAlerts,
                              onChanged: (v) => _save(
                                _settings.copyWith(chapterUpdateAlerts: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('Quiet hours (22:00 – 07:00)'),
                              subtitle: const Text(
                                'Silence non-essential chapter update alerts overnight',
                              ),
                              value: _settings.quietHoursEnabled,
                              onChanged: (v) => _save(
                                _settings.copyWith(quietHoursEnabled: v),
                              ),
                            ),
                            if (isAndroid)
                              ActionTile(
                                icon: Icons.settings_applications_outlined,
                                title: 'Open Android notification settings',
                                subtitle: 'Manage channels & permissions in Android OS Settings',
                                onTap: () async {
                                  final ok = await platformNotificationBridge
                                      .openOsNotificationSettings();
                                  if (!ok && context.mounted) {
                                    notify(
                                      context,
                                      'Open Android Settings → Apps → NextReader → Notifications.',
                                    );
                                  }
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Background Downloads & Lifecycle',
                          icon: Icons.schedule_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: const Text(
                                'Background download scheduling',
                              ),
                              subtitle: const Text(
                                'Resume pending download queues & chapter checks automatically',
                              ),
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
                                            ? 'Manual'
                                            : 'Every ${hours}h',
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
                              title: const Text(
                                'Wi-Fi only background downloads',
                              ),
                              value: _settings.wifiOnlyDownloads,
                              onChanged: (v) => _save(
                                _settings.copyWith(wifiOnlyDownloads: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('Require device charging'),
                              value: _settings.chargingOnlyBackground,
                              onChanged: (v) => _save(
                                _settings.copyWith(chargingOnlyBackground: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('Pause on low battery'),
                              value: _settings.pauseOnLowBattery,
                              onChanged: (v) => _save(
                                _settings.copyWith(pauseOnLowBattery: v),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              title: const Text('Resume queues on foreground'),
                              subtitle: const Text(
                                'Automatically resume interrupted transfers when returning to the app',
                              ),
                              value: _settings.resumeTasksOnForeground,
                              onChanged: (v) => _save(
                                _settings.copyWith(resumeTasksOnForeground: v),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Desktop Multi-Window & Biometrics',
                          icon: Icons.window_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              title: const Text('Multi-window book launching'),
                              subtitle: Text(
                                multiWindowOpener.supported
                                    ? 'Enable "Open in new window" on Book Detail (opens a new tab/window)'
                                    : 'Available on Windows/Linux/macOS desktop and Web',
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
                                  final supported = snapshot.data == true;
                                  return ListTile(
                                    leading: const Icon(Icons.fingerprint),
                                    title: const Text(
                                      'Biometric hardware enrollment',
                                    ),
                                    subtitle: Text(
                                      supported
                                          ? (security.profile.deviceUnlock
                                                ? 'Hardware enrolled & enabled in App Lock'
                                                : 'Hardware available — enable under Security & Privacy → App Lock')
                                          : 'No enrolled biometric hardware detected in this runtime',
                                    ),
                                  );
                                },
                              )
                            else
                              const ListTile(
                                leading: Icon(Icons.fingerprint),
                                title: Text('Biometric hardware enrollment'),
                                subtitle: Text(
                                  'Uses Android BiometricPrompt / Windows Hello when running natively',
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'OS Deep Links (nextreader://)',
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
                                  'Supported URI routes: nextreader://book/<id>, nextreader://reader/<id>/<ch>, nextreader://oauth/callback, nextreader://source/add?repo=<https>, nextreader://community',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: Space.md),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        key: const ValueKey('deeplink-input'),
                                        controller: _deepLinkCtrl,
                                        decoration: const InputDecoration(
                                          labelText: 'Test deep link URI',
                                          isDense: true,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: Space.sm),
                                    FilledButton.tonal(
                                      onPressed: _handleTestDeepLink,
                                      child: const Text('Dispatch'),
                                    ),
                                  ],
                                ),
                                if (_deepLinkPreview != null) ...[
                                  const SizedBox(height: Space.sm),
                                  Text(
                                    'Parsed: $_deepLinkPreview',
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
