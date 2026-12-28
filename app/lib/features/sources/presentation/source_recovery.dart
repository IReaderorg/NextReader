import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart' show confirmReaderAction;
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_preferences.dart';
import '../domain/wasm_backend.dart';
import '../source_services.dart' show openExternalBrowser;
import 'shared.dart';
import 'source_report_sheet.dart';
import 'source_settings_page.dart';

/// Never derive an action or a destination from the provider's error text.
class SourceRecovery extends StatelessWidget {
  const SourceRecovery({
    super.key,
    required this.issue,
    this.source,
    this.registry,
    this.name,
    this.retry,
    this.onPlaybackSettingsClosed,
  });

  final SourceIssue issue;
  final Source? source;
  final SourceRegistry? registry;
  final String? name;
  final VoidCallback? retry;
  final VoidCallback? onPlaybackSettingsClosed;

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

  // Only the approved origin may leave the app. No book URL, query, cookie,
  // challenge marker or credential is shared with the external browser.
  Uri? _website(Source selected) {
    try {
      final page = sourceUrl(selected.base.toString());
      if (selected.effectiveOrigins.contains(page.origin)) {
        return Uri.parse(page.origin);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> _open(
    BuildContext context,
    InstalledSource item,
    Uri site,
  ) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        context.mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        identical(_current(), item) &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.aboutExternal,
      issue == SourceIssue.verificationRequired
          ? '${site.origin}\n\n${s.networkBrowser}'
          : site.origin,
      action: s.open,
    );
    if (!approved || !context.mounted || !current()) return;
    try {
      if (await openExternalBrowser(site)) return;
    } catch (_) {
      // The launcher can include the destination in its exception.
    }
    if (context.mounted && current()) {
      final labels = context.l10n;
      notify(
        context,
        issue == SourceIssue.verificationRequired
            ? labels.safeVerifyOpenFailed
            : labels.aboutCannotOpen,
      );
    }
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
        final site = _website(item.source);
        if (site == null) return null;
        return TextButton.icon(
          icon: const Icon(Icons.open_in_new_rounded),
          label: Text(s.sourceOpenSite),
          onPressed: () => _open(context, item, site),
        );
      case SourceIssue.contentUnavailable when onPlaybackSettingsClosed != null:
      case SourceIssue.permissionDenied:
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
    );
  }
}
