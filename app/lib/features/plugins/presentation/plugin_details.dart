part of 'plugins_page.dart';

enum _Command { configure, run, check, rollback, remove }

class _Details extends StatelessWidget {
  const _Details({
    required this.plugin,
    required this.canConfigure,
    required this.canRun,
  });

  final PluginPackage plugin;
  final bool canConfigure;
  final bool canRun;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final kind = plugin.info.kind;
    void choose(_Command value) => Navigator.pop(context, value);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Identity(plugin.info, url: plugin.repositoryUrl, preview: plugin),
          const SizedBox(height: Space.lg),
          SettingsGroup(
            children: [
              if (canRun)
                ActionTile(
                  icon: Icons.play_arrow_rounded,
                  title: s.pluginRun,
                  onTap: () => choose(_Command.run),
                )
              else if (plugin.enabled && kind == PluginKind.tool)
                ListTile(title: Text(s.pluginUnsupported)),
              if (canConfigure)
                ActionTile(
                  icon: Icons.tune_rounded,
                  title: switch (kind) {
                    PluginKind.theme => s.appearance,
                    PluginKind.timer => s.readingBreakTitle,
                    PluginKind.tts => s.appHomeStudio,
                    PluginKind.translation => s.readingRuleTitle,
                    PluginKind.tool => s.pluginRun,
                  },
                  onTap: () => choose(_Command.configure),
                ),
              if (plugin.repositoryUrl != null)
                ActionTile(
                  icon: Icons.system_update_alt_rounded,
                  title: s.checkForUpdates,
                  onTap: () => choose(_Command.check),
                ),
              if (plugin.rollbackVersion case final version?)
                ActionTile(
                  icon: Icons.restore_rounded,
                  title: version == 0
                      ? s.pluginGroupRollback
                      : s.pluginRollback(version.toString()),
                  onTap: () => choose(_Command.rollback),
                ),
              ActionTile(
                icon: Icons.delete_outline_rounded,
                title: s.uninstall,
                onTap: () => choose(_Command.remove),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Identity extends StatelessWidget {
  const _Identity(this.info, {this.url, this.preview});
  final PluginOffer info;
  final PluginPackage? preview;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final endpoint = preview?.speech?.address ?? preview?.translation?.endpoint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(info.kind.icon),
            const SizedBox(width: Space.md),
            Expanded(child: Text(info.name, style: type.titleLarge)),
            const CloseButton(),
          ],
        ),
        Text(info.subtitle(s), style: type.bodyMedium),
        const SizedBox(height: Space.md),
        Text(info.description),
        if (endpoint != null)
          SelectableText(endpoint, textDirection: TextDirection.ltr),
        const SizedBox(height: Space.sm),
        Text(info.kind.hint(s)),
        const SizedBox(height: Space.lg),
        SelectableText(
          info.id,
          textDirection: TextDirection.ltr,
          style: type.labelLarge,
        ),
        if (url != null)
          SelectableText(
            url!,
            textDirection: TextDirection.ltr,
            style: type.bodySmall,
          )
        else
          Text(s.pluginLocal, style: type.bodySmall),
        Text(s.pluginSize(info.size.toString()), style: type.bodySmall),
        const SizedBox(height: Space.sm),
        Text(s.pluginDigest, style: type.labelLarge),
        SelectableText(
          info.sha256,
          textDirection: TextDirection.ltr,
          style: type.bodySmall,
        ),
      ],
    );
  }
}

Future<void> _review(
  BuildContext context,
  PluginController controller,
  PluginOffer offer,
  int revision, {
  String? url,
  Uint8List? bytes,
  PluginPackage? preview,
}) async {
  final before = controller.library?.installed
      .where((p) => p.info.id == offer.id)
      .firstOrNull;
  final s = context.l10n;
  if (before != null) {
    if (before.repositoryUrl != url ||
        !before.info.sameKind(offer) ||
        offer.version < before.info.version) {
      throw const PluginFailure(PluginIssue.conflict);
    }
    if (before.info.version == offer.version) {
      if (before.info.sha256 != offer.sha256) {
        throw const PluginFailure(PluginIssue.mismatch);
      }
      notify(context, s.pluginCurrent);
      return;
    }
  }

  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final store = controller.store;
  final reviewed = bytes == null && url != null && store is ReviewedPluginStore;
  final approved = await sheet<bool>(
    context,
    SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Identity(offer, url: url, preview: preview),
          const SizedBox(height: Space.lg),
          Text(s.pluginTrust),
          if (reviewed) ...[
            const SizedBox(height: Space.sm),
            Text(s.pluginPreviewFetch),
          ],
          const SizedBox(height: Space.lg),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.download_outlined),
            label: Text(
              reviewed
                  ? s.pluginReview
                  : before == null
                  ? s.install
                  : s.update,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
        ],
      ),
    ),
  );
  if (approved != true ||
      !context.mounted ||
      security?.sealed == true ||
      session != security?.coverSession) {
    return;
  }
  if (revision != controller.library?.revision) {
    throw const PluginFailure(PluginIssue.stale);
  }
  bool current() =>
      context.mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
      security?.sealed != true &&
      session == security?.coverSession &&
      revision == controller.library?.revision;
  final PluginLibrary next;
  if (bytes != null) {
    next = await store.importFile(bytes, offer.sha256, revision);
  } else if (url != null && store is ReviewedPluginStore) {
    final plan = await store.previewInstall(
      url,
      offer,
      revision,
      approved: current,
    );
    if (!context.mounted || !current()) return;
    final accepted = await _confirmPackages(
      context,
      controller,
      url,
      plan.packages,
      roots: {offer.id},
      action: before == null ? s.install : s.update,
    );
    if (!accepted || !current()) return;
    next = await plan.apply(current);
  } else {
    next = await store.install(url!, offer, revision);
  }
  controller.accept(next);
  if (!context.mounted ||
      security?.sealed == true ||
      session != security?.coverSession) {
    return;
  }
  notify(context, context.l10n.pluginReady(offer.name));
}
