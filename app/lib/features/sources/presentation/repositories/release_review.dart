import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../../../../l10n/app_strings.dart';
import '../../../security/security_controller.dart';
import '../../domain/registry.dart';
import '../../domain/repositories/releases.dart';
import '../../domain/source.dart';
import '../shared.dart';
import 'release_policy.dart';

String indexSummary(AppStrings s, RepositoryReview review) => [
  review.signed ? s.repoReleaseSigned : s.repoReleaseUnsigned,
  releaseChannel(s, review.channel),
  if (review.sequence case final value?) s.repoReleaseSequence(value),
  if (review.unchanged) s.repoReleaseUnchanged,
].join(' · ');

String releaseSummary(AppStrings s, RepositoryRelease release) => [
  if (release.previous) s.repoReleasePrevious,
  releaseChannel(s, release.channel),
  if (release.size case final size?) s.pluginSize(size.toString()),
  if (release.held) s.repoReleaseHeld,
  if (!release.compatible) s.repoReleaseIncompatible,
].join(' · ');

String _maintenance(AppStrings s, String maintenance) => switch (maintenance) {
  'active' => s.repoReleaseActive,
  'maintenance' => s.repoReleaseMaintained,
  'archived' => s.repoReleaseArchived,
  'deprecated' => s.sourceHealthDeprecated,
  _ => s.unknown,
};

enum _Choice { approve, settings }

Future<bool> reviewRepositoryRelease(
  BuildContext context,
  WasmRepoEntry entry, {
  required SourceRegistry registry,
  required String details,
  required String title,
  required bool canInstall,
  RepositoryPolicyStore? store,
  Future<void> Function()? settings,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final previous = registry.find(entry.id);
  bool active() =>
      context.mounted &&
      security?.sealed != true &&
      security?.coverSession == session &&
      registry.allows(entry.adult) &&
      identical(previous, registry.find(entry.id));
  if (!active()) return false;
  final release = entry.release!;
  final result = await sheet<_Choice>(
    context,
    sourceAccess(registry, entry.adult, (dialog) {
      final s = dialog.l10n;
      final theme = Theme.of(dialog);
      final label = theme.textTheme.titleSmall;
      final allow = canInstall && entry.installable;
      return SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(allow ? title : entry.name, style: theme.textTheme.titleLarge),
            const SizedBox(height: Space.md),
            Text(s.repoReleasePrimary, style: label),
            SelectableText(release.repository.toString(), textDirection: TextDirection.ltr),
            Text(
              release.signed ? s.repoReleaseSigned : s.repoReleaseUnsigned,
              style: label,
            ),
            Text(releaseSummary(s, release)),
            if (entry.description.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(entry.description),
            ],
            const Divider(),
            Text([s.rating, entry.adult ? s.sourceHubAdult : s.general].join(' · ')),
            Text([s.repoReleaseMaintenance, _maintenance(s, release.maintenance)].join(' · ')),
            SelectableText(details),
            if (release.dependencies.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.repoReleaseDependencies, style: label),
              SelectableText(release.dependencies.join('\n')),
            ],
            if (release.replacements.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.repoReleaseReplacements, style: label),
              SelectableText(release.replacements.join('\n')),
            ],
            if (release.changelog.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.repoReleaseChanges, style: label),
              Text(release.changelog),
            ],
            if (store != null && release.screenshots.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.repoReleaseScreenshots, style: label),
              _Screenshots(store: store, release: release, active: active),
            ],
            if (settings != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.tune_rounded),
                  label: Text(s.repoReleasePackage),
                  onPressed: () => Navigator.pop(dialog, _Choice.settings),
                ),
              ),
            const SizedBox(height: Space.md),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(allow ? s.cancel : s.close),
                ),
                if (allow)
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, _Choice.approve),
                    child: Text(s.sourceRecoveryApprove),
                  ),
              ],
            ),
          ],
        ),
      );
    }),
  );
  if (!active()) return false;
  if (result == _Choice.settings) await settings?.call();
  return result == _Choice.approve && canInstall && entry.installable;
}

class _Screenshots extends StatefulWidget {
  const _Screenshots({
    required this.store,
    required this.release,
    required this.active,
  });
  final RepositoryPolicyStore store;
  final RepositoryRelease release;
  final bool Function() active;

  @override
  State<_Screenshots> createState() => _ScreenshotsState();
}

class _ScreenshotsState extends State<_Screenshots> {
  Uint8List? _image;
  SourceIssue? _error;
  bool _loading = false;

  Future<void> _open(int index) async {
    bool active() => mounted && widget.active();
    if (_loading || !active()) return;
    final release = widget.release;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.repoReleaseScreenshot,
      [
        s.repoReleaseScreenshotHint,
        release.repository.origin,
      ].join('\n'),
      action: s.approve,
    );
    if (!approved || !active()) return;
    setState(() {
      _error = null;
      _image = null;
      _loading = true;
    });
    try {
      final image = await widget.store.repositoryScreenshot(
        release,
        index,
        approved: active,
      );
      if (active()) _image = image;
    } catch (error) {
      if (active()) _error = SourceFailure.reason(error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            for (var i = 0; i < widget.release.screenshots.length; i++)
              OutlinedButton.icon(
                icon: const Icon(Icons.image_outlined),
                onPressed: _loading ? null : () => _open(i),
                label: Text([s.repoReleaseScreenshot, i + 1].join(' · ')),
              ),
          ],
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error case final issue?) Text(issue.label(s)),
        if (_image case final bytes? when widget.active())
          Image.memory(
            bytes,
            cacheWidth: 720,
            fit: BoxFit.contain,
            semanticLabel: s.repoReleaseScreenshot,
            errorBuilder: (_, _, _) => Text(s.repoReleaseIntegrity),
          ),
      ],
    );
  }
}
