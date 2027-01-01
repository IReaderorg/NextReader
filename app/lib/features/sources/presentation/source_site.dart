import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart';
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
    this.page,
    this.recoverSession = false,
    this.showLabel = false,
    this.retry,
  });

  final SourceRegistry registry;
  final Source source;
  final Uri? page;
  final bool recoverSession;
  final bool showLabel;
  final VoidCallback? retry;

  /// Projected guest identities have no public website. The engine rechecks
  /// the destination and the installation when opening an actual page.
  static bool hasPublicLocation(Uri page) =>
      !page.path.startsWith('/.omnira/illustrated/v1/');

  @override
  State<SourceSiteButton> createState() => _SourceSiteButtonState();
}

class _SourceSiteButtonState extends State<SourceSiteButton> {
  StreamController<void>? _active;
  bool Function()? _ownsContext;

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
    _ownsContext = null;
    if (pending != null && !pending.isClosed) pending.add(null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ownsContext?.call() == false) _invalidate();
  }

  @override
  void didUpdateWidget(SourceSiteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source) ||
        !identical(widget.registry, oldWidget.registry) ||
        widget.page != oldWidget.page ||
        widget.retry != oldWidget.retry ||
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
    final page = widget.page;
    final origin = page ?? entry?.source.website;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (entry == null ||
        origin == null ||
        !SourceSiteButton.hasPublicLocation(origin) ||
        route?.isCurrent != true ||
        _active != null ||
        security?.sealed == true ||
        reading?.incognito == true) {
      return;
    }
    final session = security?.coverSession;
    final retry = widget.retry;
    final registry = widget.registry;
    final backend = registry.repository;
    final labels = sourceSiteLabels(context);
    final s = context.l10n;
    final signal = StreamController<void>.broadcast(sync: true);
    setState(() => _active = signal);
    // Native sign-in can present its own route inside visitSite. Desktop
    // visits run in a separate window, so covering this route retires them.
    var presenting = !kIsWeb && widget.recoverSession;
    _ownsContext = () =>
        identical(ModalRoute.of(context), route) &&
        (presenting || route?.isCurrent == true) &&
        identical(SecurityScope.maybeOf(context), security) &&
        identical(ReadingScope.maybeOf(context), reading);
    var cancelled = false;
    bool current() =>
        mounted &&
        !cancelled &&
        identical(_active, signal) &&
        route?.isActive == true &&
        (presenting || route?.isCurrent == true) &&
        identical(_selection, entry) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        reading?.incognito != true;
    void changed() {
      if (!current() && !cancelled && !signal.isClosed) {
        cancelled = true;
        signal.add(null);
      }
    }

    final changes = registry.changes.listen((_) => changed());
    security?.addListener(changed);
    reading?.addListener(changed);
    try {
      final SiteVisit visit;
      if (page != null) {
        if (backend is! SourcePageSiteAccess || widget.recoverSession) {
          throw const SourceFailure(SourceIssue.nativeVerification);
        }
        visit = await (backend as SourcePageSiteAccess).visitPage(
          entry.source,
          page,
          labels: labels,
          current: current,
          changes: signal.stream,
        );
      } else {
        visit = backend is SourceSiteAccess
            ? await (backend as SourceSiteAccess).visitSite(
                entry.source,
                recoverSession: widget.recoverSession,
                labels: labels,
                current: current,
                changes: signal.stream,
              )
            : SiteVisit.nativeBrowser;
      }
      if (!mounted || !current() || route?.isCurrent != true) return;
      presenting = visit == SiteVisit.nativeBrowser;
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
      if (mounted &&
          accepted == true &&
          current() &&
          route?.isCurrent == true) {
        context
            .getInheritedWidgetOfExactType<DownloadScope>()
            ?.downloads
            .covers
            ?.sessionChanged(entry.source);
        retry?.call();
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
        _ownsContext = null;
        setState(() => _active = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final location = widget.page ?? widget.source.website;
    if (_selection == null ||
        location == null ||
        !SourceSiteButton.hasPublicLocation(location) ||
        ReadingScope.maybeOf(context)?.incognito == true) {
      return const SizedBox.shrink();
    }
    final label = widget.page == null
        ? context.l10n.sourceOpenSite
        : context.l10n.bookWebsite;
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
