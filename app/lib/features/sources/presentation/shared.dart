import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart' show notify;
import 'package:omnira/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../source_labels.dart';

export 'package:omnira/design/controls.dart' show notify;

export '../source_labels.dart' show SourceIssueLabel;

/// Refresh the currently approved listing. Its content owns loading progress.
class SourceRefreshButton extends StatelessWidget {
  const SourceRefreshButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: context.l10n.refresh,
    onPressed: onPressed,
    icon: const Icon(Icons.refresh_rounded),
  );
}

String sourceMessage(AppStrings labels, Object? error) {
  if (error is SourceFailure &&
      error.issue == SourceIssue.cancelled &&
      error.operation == SourceOperation.verify) {
    return labels.safeVerifyCancelled;
  }
  return SourceFailure.reason(error).label(labels);
}

String sourceSubtitle(Source source) => [
  source.base.host,
  source.language,
  'v${source.versionLabel}',
  if (source.adult) '18+',
].join(' · ');

/// Only negotiated roles are labeled. Legacy installations stay unchanged.
String? sourceRoleLabel(AppStrings s, Source source) {
  if (source.extractorOnly) return s.sourceRoleExtractorOnly;
  if (source.metadataOnly) return s.sourceRoleMetadataOnly;
  if (source.extractor) return s.sourceRoleWithExtractor;
  return null;
}

/// A page may outlive the authorization that populated it. Check again when
/// privacy changes, including while a second route covers this one.
Widget sourceAccess(SourceRegistry registry, bool adult, WidgetBuilder build) {
  if (!adult) return Builder(builder: build);
  return StreamBuilder<void>(
    stream: registry.changes,
    builder: (context, _) =>
        registry.allows(adult) ? build(context) : const ClosedSource(),
  );
}

class ClosedSource extends StatelessWidget {
  const ClosedSource({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.l10n.adultContentLock)),
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SourceMessage(
            context.l10n.requireAuthenticationForAdultSources,
            icon: Icons.lock_outline,
          ),
          const AdultAccessButton(),
        ],
      ),
    ),
  );
}

class SourceMessage extends StatelessWidget {
  const SourceMessage(
    this.text, {
    super.key,
    this.retry,
    this.action,
    this.details,
    this.icon = Icons.cloud_off_outlined,
  });
  final String text;
  final VoidCallback? retry;
  final Widget? action;
  final String? details;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      vertical: Space.section,
      horizontal: Space.page,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: Space.md),
        Text(text, textAlign: TextAlign.center),
        ?action,
        if (retry != null)
          TextButton(onPressed: retry, child: Text(context.l10n.tryAgain)),
        if (details case final info? when info.isNotEmpty)
          _ErrorDetailsToggle(details: info),
      ],
    ),
  );
}

class _ErrorDetailsToggle extends StatefulWidget {
  const _ErrorDetailsToggle({required this.details});
  final String details;

  @override
  State<_ErrorDetailsToggle> createState() => _ErrorDetailsToggleState();
}

class _ErrorDetailsToggleState extends State<_ErrorDetailsToggle> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          onPressed: () => setState(() => _expanded = !_expanded),
          icon: Icon(
            _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 18,
          ),
          label: Text(s.sourceReportTitle),
        ),
        if (_expanded)
          Container(
            margin: const EdgeInsets.only(top: Space.xs),
            padding: const EdgeInsets.symmetric(
              horizontal: Space.md,
              vertical: Space.sm,
            ),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(Space.sm),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SelectableText(
                    widget.details,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                IconButton(
                  tooltip: s.copy,
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: widget.details),
                    );
                    if (context.mounted) notify(context, s.copied);
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class SourceBody extends StatelessWidget {
  const SourceBody({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: child,
      ),
    ),
  );
}
