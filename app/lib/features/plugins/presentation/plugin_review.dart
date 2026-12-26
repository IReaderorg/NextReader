part of 'plugins_page.dart';

/// Keep every change visible before the final button. The host rechecks the
/// package pins, dependency graph and installed revision when applying.
Future<bool> _confirmPackages(
  BuildContext context,
  PluginController controller,
  String repository,
  List<PluginInstallEntry> packages, {
  required Set<String> roots,
  required String action,
  bool bulk = false,
}) async {
  final installed = {
    for (final item in controller.library!.installed) item.info.id: item,
  };
  final ids = <String>{};
  final disabled = <String>{};
  for (final entry in packages) {
    final id = entry.offer.id;
    final current = installed[id];
    if (!ids.add(id) ||
        (entry.action == PluginInstallAction.reuse &&
            current?.info.sha256 != entry.offer.sha256)) {
      throw const PluginFailure(PluginIssue.stale);
    }
    if (!roots.contains(id) && current?.enabled == false) disabled.add(id);
  }
  if (!ids.containsAll(roots)) {
    throw const PluginFailure(PluginIssue.mismatch);
  }
  return await sheet<bool>(
        context,
        ListView.builder(
          padding: Space.sheet,
          shrinkWrap: true,
          itemCount: packages.length + 2,
          itemBuilder: (context, index) {
            final s = context.l10n;
            final type = Theme.of(context).textTheme;
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.pluginReview, style: type.titleLarge),
                  const SizedBox(height: Space.sm),
                  Text(bulk ? s.pluginBatch : s.pluginReviewHint),
                  Text(repository, textDirection: TextDirection.ltr),
                  const SizedBox(height: Space.lg),
                ],
              );
            }
            if (index > packages.length) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: Space.md),
                  if (disabled.isNotEmpty)
                    Text(s.pluginEnableFirst)
                  else
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(action),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(s.cancel),
                  ),
                ],
              );
            }
            final entry = packages[index - 1];
            final offer = entry.offer;
            final change = switch (entry.action) {
              PluginInstallAction.install => s.install,
              PluginInstallAction.upgrade => s.update,
              PluginInstallAction.reuse => s.pluginReuse,
            };
            return Card.filled(
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(offer.name, style: type.titleMedium),
                    Text(offer.subtitle(s)),
                    Text(offer.id, textDirection: TextDirection.ltr),
                    Text(
                      [
                        change,
                        if (entry.priorVersion case final previous?)
                          s.sourceInstallVersion(previous),
                        if (installed[offer.id] case final prior?)
                          prior.enabled ? s.enabled : s.disabled,
                      ].join(' · '),
                      style: type.labelLarge,
                    ),
                    Text(s.pluginSize(offer.size.toString())),
                    if (entry.origin case final origin?) ...[
                      const SizedBox(height: Space.sm),
                      Text(s.pluginWebsite, style: type.labelLarge),
                      Text(origin, textDirection: TextDirection.ltr),
                    ],
                    const SizedBox(height: Space.sm),
                    Text(s.pluginDigest, style: type.labelLarge),
                    SelectableText(
                      offer.sha256,
                      style: type.bodySmall,
                      textDirection: TextDirection.ltr,
                    ),
                    if (entry.dependencies.isNotEmpty) ...[
                      const Divider(),
                      Text(s.pluginDependencies, style: type.labelLarge),
                      for (final dependency in entry.dependencies) ...[
                        Text(
                          [
                            dependency.id,
                            '≥${s.sourceInstallVersion(dependency.minVersion)}',
                            if (dependency.maxVersion case final maximum?)
                              '≤${s.sourceInstallVersion(maximum)}',
                          ].join(' · '),
                          textDirection: TextDirection.ltr,
                        ),
                        if (dependency.sha256 case final digest?)
                          Text(
                            digest,
                            textDirection: TextDirection.ltr,
                            style: type.bodySmall,
                          ),
                      ],
                    ],
                    if (disabled.contains(offer.id))
                      Text(
                        s.pluginEnableFirst,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ) ??
      false;
}
