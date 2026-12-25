import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart' show confirmReaderAction;
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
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
  });

  final SourceIssue issue;
  final Source? source;
  final SourceRegistry? registry;
  final String? name;
  final VoidCallback? retry;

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
      site.origin,
      action: s.open,
    );
    if (!approved || !context.mounted || !current()) return;
    try {
      if (await openExternalBrowser(site)) return;
    } catch (_) {
      // The launcher can include the destination in its exception.
    }
    if (context.mounted && current()) {
      notify(context, context.l10n.aboutCannotOpen);
    }
  }

  Widget? _action(BuildContext context) {
    final s = context.l10n;
    if (issue == SourceIssue.expired && retry != null) {
      return TextButton(onPressed: retry, child: Text(s.refresh));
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
      case SourceIssue.permissionDenied:
        if (backend is! WasmSourceBackend) return null;
        return TextButton.icon(
          icon: const Icon(Icons.tune_rounded),
          label: Text(s.sourceReportSettings),
          onPressed: () {
            if (!identical(_current(), item)) return;
            Navigator.of(context).push<void>(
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
          },
        );
      case SourceIssue.incompatible:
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
    final message = issue.label(s);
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
        SourceIssue.rateLimited => Icons.schedule_rounded,
        _ => Icons.info_outline_rounded,
      },
      retry: issue.canRetry ? retry : null,
      action: _action(context),
    );
  }
}
