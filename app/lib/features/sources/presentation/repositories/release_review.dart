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

// The engine owns resolution and checks its receipt again when committing.
// Never offer approval if the visible installs no longer match that review.
String? _dependencyIssue(
  AppStrings s,
  WasmRepoEntry entry,
  Map<String, InstalledSource?> installed,
) {
  if (entry.dependencyPlan.isEmpty) return null;
  final repository = entry.release!.repository;
  final root = installed[entry.id];
  if (root != null) {
    if (root.repository != repository) return s.sourceDependencyRepository;
    if (root.source.adult != entry.adult) return s.safeSourceRating;
    if (root.source.version > entry.version) return s.safeSourceDowngrade;
    if (root.source.sha256 == entry.sha256) return s.installed;
  }
  final ids = {entry.id};
  final tokens = <String>{};
  for (final member in entry.dependencyPlan) {
    final old = installed[member.id];
    final max = member.maxVersion;
    if (member.token.isEmpty ||
        !tokens.add(member.token) ||
        member.id.isEmpty ||
        !ids.add(member.id) ||
        member.sha256.isEmpty ||
        member.abi != supportedWasmAbi ||
        member.version < member.minVersion ||
        (max != null && member.version > max)) {
      return s.repoReleaseIncompatible;
    }
    if (old != null) {
      if (old.repository != repository) return s.sourceDependencyRepository;
      if (old.source.adult != member.nsfw) return s.safeSourceRating;
      if (!old.enabled) return s.sourceDependencyDisabled(member.name);
      if (old.source.version > member.version) return s.safeSourceDowngrade;
    }
    if (old?.source.version != member.installedVersion) {
      return s.repoReleaseExpired;
    }
    final matches = switch (member.action) {
      'install' => old == null,
      'update' => old != null && old.source.version < member.version,
      'reuse' => old != null &&
          old.source.version == member.version &&
          old.source.sha256 == member.sha256,
      _ => false,
    };
    if (!matches) return s.repoReleaseExpired;
  }
  return null;
}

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
  final previous = {
    entry.id: registry.find(entry.id),
    for (final member in entry.dependencyPlan) member.id: registry.find(member.id),
  };
  final approvals = <String>{};
  bool reviewed() => entry.dependencyPlan.every(
    (member) => member.action == 'reuse' || approvals.contains(member.token),
  );
  bool active() =>
      context.mounted &&
      security?.sealed != true &&
      security?.coverSession == session &&
      registry.allows(entry.requiresAdultAccess) &&
      previous.entries.every((e) => identical(e.value, registry.find(e.key)));
  if (!active()) return false;
  final release = entry.release!;
  Widget review(BuildContext dialog, StateSetter redraw) {
      final s = dialog.l10n;
      final theme = Theme.of(dialog);
      final label = theme.textTheme.titleSmall;
      final issue = active()
          ? _dependencyIssue(s, entry, previous)
          : s.repoReleaseExpired;
      final allow = canInstall && entry.installable && issue == null;
      final children = <Widget>[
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
            if (issue != null) ...[
              const SizedBox(height: Space.md),
              Text(issue, style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (entry.dependencyPlan.isNotEmpty) ...[
              const Divider(),
              Text(s.repoReleaseDependencies, style: theme.textTheme.titleMedium),
              if (allow && entry.dependencyPlan.any((m) => m.action != 'reuse'))
                Text(s.sourceDependencyReview),
              for (final member in entry.dependencyPlan)
                _MemberReview(
                  member: member,
                  installed: issue == null ? previous[member.id] : null,
                  approved: approvals.contains(member.token),
                  onChanged: !allow || member.action == 'reuse'
                      ? null
                      : (approve) => redraw(() {
                          if (approve) {
                            approvals.add(member.token);
                          } else {
                            approvals.remove(member.token);
                          }
                        }),
                ),
            ] else if (release.dependencies.isNotEmpty) ...[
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
                    onPressed: reviewed()
                        ? () => Navigator.pop(dialog, _Choice.approve)
                        : null,
                    child: Text(s.sourceRecoveryApprove),
                  ),
              ],
            ),
      ];
      if (entry.dependencyPlan.isNotEmpty) {
        return ListView(padding: Space.sheet, children: children);
      }
      return SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      );
  }

  final result = await sheet<_Choice>(
    context,
    sourceAccess(registry, entry.requiresAdultAccess, (_) {
      if (entry.dependencyPlan.isEmpty || entry.requiresAdultAccess) {
        return StatefulBuilder(builder: review);
      }
      return StreamBuilder<void>(
        stream: registry.changes,
        builder: (_, _) => StatefulBuilder(builder: review),
      );
    }),
  );
  if (!active()) return false;
  if (result == _Choice.settings) await settings?.call();
  return result == _Choice.approve && canInstall && entry.installable && reviewed();
}

class _MemberReview extends StatelessWidget {
  const _MemberReview({
    required this.member,
    required this.installed,
    required this.approved,
    required this.onChanged,
  });

  final RepositoryMember member;
  final InstalledSource? installed;
  final bool approved;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final label = theme.textTheme.titleSmall;
    final action = switch (member.action) {
      'install' => s.install,
      'update' => s.update,
      'reuse' when installed != null => s.sourceDependencyReuse,
      _ => s.unknown,
    };
    final current = member.installedVersion;
    final max = member.maxVersion;
    final reuse = member.action == 'reuse' ? installed?.source : null;
    final sites = reuse?.effectiveOrigins ?? member.origins;
    final covers = reuse?.coverOrigins ?? member.coverOrigins;
    return Card.outlined(
      margin: const EdgeInsets.only(top: Space.md),
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(member.name, style: theme.textTheme.titleMedium),
            SelectableText(s.sourceReportId(member.id)),
            Text(action, style: label),
            Text([
              if (member.action == 'update' && current != null)
                s.repositoryVersions(current, member.version)
              else
                s.sourceReportVersion(member.version),
              releaseChannel(s, member.channel),
              s.sourceRecoveryAbi(member.abi),
              if (member.size case final bytes?) s.pluginSize(s.formatNumber(bytes)),
            ].join(' · ')),
            Text([
              s.sourceReportLanguage(member.lang),
              member.nsfw ? s.sourceHubAdult : s.general,
            ].join(' · ')),
            if (max == null)
              Text(s.sourceDependencyMinimum(member.minVersion))
            else
              Text(s.sourceDependencyRange(member.minVersion, max)),
            if (member.requiredBy.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              Text(s.sourceDependencyRequiredBy, style: label),
              SelectableText(member.requiredBy.join('\n'), textDirection: TextDirection.ltr),
            ],
            const Divider(),
            if (sites.isEmpty && covers.isEmpty)
              Text(s.sourceDependencyOffline),
            if (sites.isNotEmpty) ...[
              Text(s.sourceDependencySites, style: label),
              SelectableText(sites.join('\n'), textDirection: TextDirection.ltr),
            ],
            if (covers.isNotEmpty) ...[
              Text(s.sourceDependencyCovers, style: label),
              SelectableText(covers.join('\n'), textDirection: TextDirection.ltr),
            ],
            const SizedBox(height: Space.sm),
            SelectableText(
              s.sourceReportFingerprint(member.sha256),
              style: theme.textTheme.bodySmall,
            ),
            if (onChanged case final change?)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: approved,
                title: Text(s.sourceDependencyApprove(member.id)),
                onChanged: (value) => change(value == true),
              ),
          ],
        ),
      ),
    );
  }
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
