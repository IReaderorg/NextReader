import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'challenge/webview_challenge_page.dart';
import 'shared.dart' show notify, sourceMessage;

/// Bind a user gesture to one installed source and the route that initiated it.
/// A normal visit returns only Continue or Close, never page contents.
class SourceSiteButton extends StatefulWidget {
  const SourceSiteButton({
    super.key,
    required this.registry,
    required this.source,
    this.recoverSession = false,
    this.showLabel = false,
    this.retry,
  });

  final SourceRegistry registry;
  final Source source;
  final bool recoverSession;
  final bool showLabel;
  final VoidCallback? retry;

  @override
  State<SourceSiteButton> createState() => _SourceSiteButtonState();
}

class _SourceSiteButtonState extends State<SourceSiteButton> {
  StreamController<void>? _active;

  InstalledSource? get _selection {
    final entry = widget.registry.find(widget.source.id);
    return entry != null &&
            entry.enabled &&
            identical(entry.source, widget.source)
        ? entry
        : null;
  }

  void _invalidate() {
    final pending = _active;
    _active = null;
    if (pending != null && !pending.isClosed) pending.add(null);
  }

  @override
  void didUpdateWidget(SourceSiteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source) ||
        !identical(widget.registry, oldWidget.registry) ||
        widget.recoverSession != oldWidget.recoverSession) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _invalidate();
    super.dispose();
  }

  Future<void> _open() async {
    final entry = _selection;
    final origin = entry?.source.website;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (entry == null ||
        origin == null ||
        route?.isCurrent != true ||
        _active != null ||
        security?.sealed == true ||
        reading?.incognito == true) {
      return;
    }
    final session = security?.coverSession;
    final registry = widget.registry;
    final backend = registry.repository;
    final labels = MaterialLocalizations.of(context);
    final s = context.l10n;
    final signal = StreamController<void>.broadcast(sync: true);
    setState(() => _active = signal);
    bool current() =>
        mounted &&
        identical(_active, signal) &&
        route?.isActive == true &&
        identical(_selection, entry) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        reading?.incognito != true;
    void changed() {
      if (!current() && !signal.isClosed) signal.add(null);
    }

    final changes = registry.changes.listen((_) => changed());
    security?.addListener(changed);
    reading?.addListener(changed);
    try {
      final visit = backend is SourceSiteAccess
          ? await (backend as SourceSiteAccess).visitSite(
              entry.source,
              recoverSession: widget.recoverSession,
              labels: (
                back: labels.backButtonTooltip,
                close: labels.closeButtonTooltip,
                reload: s.safeVerifyReload,
                confirm: s.continueAction,
                consent: s.sourceSessionConsent,
              ),
              current: current,
              changes: signal.stream,
            )
          : SiteVisit.nativeBrowser;
      if (!mounted || !current() || route?.isCurrent != true) return;
      final accepted = visit == SiteVisit.nativeBrowser
          ? await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => WebViewChallengePage.site(
                  origin: origin,
                  current: current,
                  changes: signal.stream,
                ),
              ),
            )
          : visit == SiteVisit.completed;
      if (accepted == true && current() && route?.isCurrent == true) {
        widget.retry?.call();
      }
    } catch (error) {
      if (!mounted || !current() || route?.isCurrent != true) return;
      if (error is SourceFailure && error.issue == SourceIssue.cancelled) {
        return;
      }
      notify(
        context,
        error is SourceFailure
            ? sourceMessage(s, error)
            : s.safeVerifyOpenFailed,
      );
    } finally {
      security?.removeListener(changed);
      reading?.removeListener(changed);
      unawaited(changes.cancel());
      unawaited(signal.close());
      if (mounted && identical(_active, signal)) {
        setState(() => _active = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_selection == null ||
        widget.source.website == null ||
        ReadingScope.maybeOf(context)?.incognito == true) {
      return const SizedBox.shrink();
    }
    final label = context.l10n.sourceOpenSite;
    final icon = _active == null
        ? const Icon(Icons.public_rounded)
        : const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
    final open = _active == null ? _open : null;
    return widget.showLabel
        ? TextButton.icon(onPressed: open, icon: icon, label: Text(label))
        : IconButton(onPressed: open, tooltip: label, icon: icon);
  }
}
