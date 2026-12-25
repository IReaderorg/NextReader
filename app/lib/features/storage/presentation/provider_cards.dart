part of 'sync_backup_page.dart';

/// Jump to mounted controls so account drafts, peer offers and in-flight
/// transfers survive switching between independent destinations.
class _ProviderCards extends StatelessWidget {
  const _ProviderCards({
    required this.drive,
    required this.personal,
    required this.webDav,
    required this.wifi,
    required this.wifiEnabled,
    required this.disable,
  });

  final GlobalKey drive, personal, webDav, wifi;
  final bool wifiEnabled;
  final VoidCallback? disable;

  void _open(GlobalKey target) {
    FocusManager.instance.primaryFocus?.unfocus();
    final section = target.currentContext;
    if (section != null) unawaited(Scrollable.ensureVisible(section));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    Widget provider(
      IconData icon,
      String title,
      String detail,
      String action,
      VoidCallback? onTap, {
      String? status,
    }) => Card.filled(
      margin: const EdgeInsets.only(bottom: Space.md),
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 32),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(title, style: theme.textTheme.titleMedium),
                      ),
                      Text(detail, style: theme.textTheme.bodyMedium),
                      if (status != null)
                        Text(
                          status,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: OutlinedButton(onPressed: onTap, child: Text(action)),
            ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        provider(
          Icons.cloud_outlined,
          s.providersDrive,
          s.providersDriveHint,
          s.providersOpenDrive,
          () => _open(drive),
        ),
        provider(
          Icons.storage_rounded,
          s.providersPersonal,
          s.providersPersonalHint,
          s.providersOpenPersonal,
          () => _open(personal),
        ),
        provider(
          Icons.dns_outlined,
          s.providersDav,
          s.providersDavHint,
          s.providersOpenDav,
          () => _open(webDav),
        ),
        provider(
          Icons.wifi_rounded,
          s.providersWifi,
          peerStore == null ? s.peerNative : s.peerEnable,
          s.providersOpenWifi,
          () => _open(wifi),
          status: wifiEnabled ? s.enabled : s.disabled,
        ),
        provider(
          Icons.cloud_off_outlined,
          s.disabled,
          s.providersStopHint,
          s.providersStop,
          disable,
        ),
      ],
    );
  }
}
