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
  VoidCallback? onDownloads,
  ValueChanged<AppDeepLink>? onDeepLink,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        PlatformSettingsPage(onDownloads: onDownloads, onDeepLink: onDeepLink),
  ),
);

class PlatformSettingsPage extends StatefulWidget {
  const PlatformSettingsPage({super.key, this.onDownloads, this.onDeepLink});

  final VoidCallback? onDownloads;
  final ValueChanged<AppDeepLink>? onDeepLink;

  @override
  State<PlatformSettingsPage> createState() => _PlatformSettingsPageState();
}

class _PlatformSettingsPageState extends State<PlatformSettingsPage> {
  final _deepLinkCtrl = TextEditingController(text: 'nextreader://book/1');
  AppDeepLink? _deepLinkPreview;

  @override
  void dispose() {
    _deepLinkCtrl.dispose();
    super.dispose();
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final security = SecurityScope.maybeOf(context);
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return Scaffold(
      appBar: AppBar(title: Text(s.storageHubPlatform)),
      body: SafeArea(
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
                  SectionHeader(
                    s.optionsBackground,
                    icon: Icons.download_outlined,
                  ),
                  SettingsGroup(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.signal_cellular_alt),
                        title: Text(s.optionsDownloadConnection),
                        subtitle: Text(
                          kIsWeb
                              ? s.optionsWebTransferLimits
                              : s.optionsTransferLimits,
                        ),
                      ),
                      if (widget.onDownloads case final open?)
                        ActionTile(
                          icon: Icons.download_outlined,
                          title: s.downloads,
                          subtitle: s.optionsManualTransfers,
                          onTap: open,
                        )
                      else
                        ListTile(
                          leading: const Icon(Icons.download_outlined),
                          title: Text(s.downloads),
                          subtitle: Text(s.optionsManualTransfers),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.lg),
                  SectionHeader(
                    s.optionsNotificationSettings,
                    icon: Icons.notifications_active_outlined,
                  ),
                  SettingsGroup(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.notifications_off_outlined),
                        title: Text(s.optionsAlertLimits),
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
                  SectionHeader(s.optionsDesktop, icon: Icons.devices_rounded),
                  SettingsGroup(
                    children: [
                      if (multiWindowOpener.supported)
                        ListTile(
                          leading: const Icon(Icons.window_rounded),
                          title: Text(s.optionsNewWindow),
                          subtitle: Text(s.optionsNewWindowHint),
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
                  SectionHeader(s.cloudLinkTitle, icon: Icons.link_rounded),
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
                                  MediaQuery.textScalerOf(context).scale(360)) {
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
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.primary,
                              ),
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
