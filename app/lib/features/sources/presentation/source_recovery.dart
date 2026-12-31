import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_preferences.dart';
import '../domain/wasm_backend.dart';
import 'shared.dart';
import 'source_report_sheet.dart';
import 'source_settings_page.dart';
import 'source_site.dart';

/// Never derive an action or a destination from the provider's error text.
class SourceRecovery extends StatelessWidget {
  const SourceRecovery({
    super.key,
    required this.issue,
    this.source,
    this.registry,
    this.name,
    this.retry,
    this.details,
    this.onPlaybackSettingsClosed,
  });

  final SourceIssue issue;
  final Source? source;
  final SourceRegistry? registry;
  final String? name;
  final VoidCallback? retry;
  final String? details;
  final VoidCallback? onPlaybackSettingsClosed;

  static final _safeCode = RegExp(r'^[a-zA-Z0-9._:/ -]{2,64}$');

  /// Build a privacy-safe diagnostic summary (never exposes URLs, paths,
  /// query strings, tokens or raw guest prose).
  static String safeDetails(Object? error, {Source? source}) {
    final parts = <String>[];
    final issue = SourceFailure.reason(error);
    parts.add(issue.name);
    if (error is SourceFailure) {
      parts.add(error.operation.name);
      final causeText = error.cause?.toString().trim();
      if (causeText != null &&
          causeText.isNotEmpty &&
          !causeText.contains('://') &&
          !causeText.contains('?') &&
          !causeText.contains('=') &&
          _safeCode.hasMatch(causeText)) {
        parts.add(causeText);
      }
    }
    if (source != null) parts.add(source.id);
    return parts.join(' · ');
  }

  // Only an empty host-managed playback schema can offer setup. Never
  // interpret a source's error message as a request to configure a server.
  static Future<bool> needsPlaybackSetup(
    SourceRegistry registry,
    Source source,
  ) async {
    final Object backend = registry.repository;
    if (backend is! SourcePreferenceStore) return false;
    final SourcePreferenceStore store = backend;
    if (backend is! WasmSourceBackend) return false;
    try {
      final settings = await store.sourcePreferences(source);
      return settings?.needsPlaybackService == true;
    } catch (_) {
      // If the local settings are unavailable, keep the playback error.
      return false;
    }
  }

  InstalledSource? _current() {
    final selected = source;
    if (selected == null) return null;
    final item = registry?.find(selected.id);
    if (item == null || !item.enabled || !identical(item.source, selected)) {
      return null;
    }
    return item;
  }

  VoidCallback? _retry(BuildContext context) {
    final request = retry;
    if (request == null) return null;
    final item = _current();
    if (registry != null && source != null && item == null) return null;
    return () {
      if (!context.mounted ||
          ModalRoute.of(context)?.isCurrent == false ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return;
      }
      if (item != null && !identical(_current(), item)) {
        notify(context, context.l10n.sourceStaleModule);
        return;
      }
      request();
    };
  }

  Widget? _action(BuildContext context) {
    final s = context.l10n;
    if (issue == SourceIssue.expired) {
      final refresh = _retry(context);
      if (refresh == null) return null;
      return TextButton(onPressed: refresh, child: Text(s.refresh));
    }
    final item = _current();
    final owner = registry;
    if (owner == null || item == null) return null;
    final backend = owner.repository;
    switch (issue) {
      case SourceIssue.authentication:
      case SourceIssue.subscription:
      case SourceIssue.verificationRequired:
        if (item.source.website == null) return null;
        return SourceSiteButton(
          key: ValueKey(issue),
          registry: owner,
          source: item.source,
          recoverSession: issue != SourceIssue.subscription,
          // SourceSiteButton already guards the route, selection and session.
          // A fresh wrapper on each rebuild would retire the same operation.
          retry: retry,
          showLabel: true,
        );
      case SourceIssue.permissionDenied:
        final actions = <Widget>[
          if (item.source.website != null)
            SourceSiteButton(
              key: ValueKey(issue),
              registry: owner,
              source: item.source,
              recoverSession: true,
              retry: retry,
              showLabel: true,
            ),
          if (backend is WasmSourceBackend)
            TextButton.icon(
              icon: const Icon(Icons.tune_rounded),
              label: Text(s.sourceReportSettings),
              onPressed: () async {
                if (!identical(_current(), item)) return;
                await Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => sourceAccess(
                      owner,
                      item.source.adult,
                      (_) => SourceSettingsPage(
                        source: item.source,
                        registry: owner,
                        backend: backend,
                      ),
                    ),
                  ),
                );
                if (context.mounted && identical(_current(), item)) {
                  onPlaybackSettingsClosed?.call();
                }
              },
            ),
        ];
        if (actions.isEmpty) return null;
        if (actions.length == 1) return actions.single;
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: actions,
        );
      case SourceIssue.contentUnavailable when onPlaybackSettingsClosed != null:
        if (backend is! WasmSourceBackend) return null;
        return TextButton.icon(
          icon: const Icon(Icons.tune_rounded),
          label: Text(s.sourceReportSettings),
          onPressed: () async {
            if (!identical(_current(), item)) return;
            await Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => sourceAccess(
                  owner,
                  item.source.adult,
                  (_) => SourceSettingsPage(
                    source: item.source,
                    registry: owner,
                    backend: backend,
                  ),
                ),
              ),
            );
            if (context.mounted && identical(_current(), item)) {
              onPlaybackSettingsClosed?.call();
            }
          },
        );
      case SourceIssue.incompatible:
      case SourceIssue.staleModule:
      case SourceIssue.invalidResponse:
      case SourceIssue.catalogInvalid:
      case SourceIssue.content:
        if (backend is! WasmSourceBackend) return null;
        return TextButton.icon(
          icon: const Icon(Icons.assignment_outlined),
          label: Text(s.sourceReportRecoveryTitle),
          onPressed: () {
            if (identical(_current(), item)) {
              showSourceReportSheet(context, item, registry: owner);
            }
          },
        );
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    // A stopped request is not a failed verification. Offer only an explicit
    // restart of that request, never a replay of a multi-source search.
    if (issue == SourceIssue.cancelled) {
      final restart = _retry(context);
      return restart == null
          ? const SizedBox.shrink()
          : TextButton.icon(
              onPressed: restart,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(s.tryAgain),
            );
    }
    // A plain verification code has no challenge URL or cookie handoff.
    final verification = issue == SourceIssue.verificationRequired;
    final message = switch (issue) {
      SourceIssue.contentUnavailable when onPlaybackSettingsClosed != null =>
        s.sourcePlaybackSetup,
      SourceIssue.verificationRequired => s.sourceHealthVerify,
      _ => issue.label(s),
    };
    final action = _action(context);
    final sourceName = name;
    return SourceMessage(
      sourceName == null ? message : s.safeSourceProblem(sourceName, message),
      icon: switch (issue) {
        SourceIssue.authentication ||
        SourceIssue.permissionDenied ||
        SourceIssue.subscription => Icons.lock_outline,
        SourceIssue.verificationRequired ||
        SourceIssue.verification => Icons.verified_user_outlined,
        SourceIssue.network => Icons.cloud_off_outlined,
        SourceIssue.rateLimited ||
        SourceIssue.timeout => Icons.schedule_rounded,
        _ => Icons.info_outline_rounded,
      },
      // Re-fetch a truncated catalog only for the selected source. Keep it
      // out of the shared retry policy for multi-source searches.
      retry:
          issue.canRetry ||
              issue == SourceIssue.catalogLimit ||
              onPlaybackSettingsClosed != null
          ? _retry(context)
          : null,
      action: verification && action == null
          ? Text(
              s.sourcePreferenceAccessUnavailable,
              textAlign: TextAlign.center,
            )
          : action,
      details: details,
    );
  }
}
