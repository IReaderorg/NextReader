import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart';
import '../../security/security_controller.dart';
import '../domain/public_book_page.dart';
import '../domain/registry.dart';
import '../domain/webview_handoff.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'book_web_view.dart';
import 'web_book_snapshot.dart';
import 'challenge/webview_challenge_page.dart';
import 'shared.dart' show SourceIssueLabel, SourceMessage;

typedef _BookSite = ({
  BookPageTarget target,
  ({int index, Uri url})? chapter,
  SourceRegistry registry,
  InstalledSource? shown,
  SourceBookSiteAccess backend,
});

/// The linked book action is the only entry. Never start a browser from build,
/// a challenge request, a resumed session or a remote browser fallback.
Future<bool> showBookWebPage(
  BuildContext context, {
  required BookPageTarget target,
  required String title,
  required VoidCallback onCommitted,
  bool preview = false,
  ({int index, Uri url})? chapter,
  bool Function()? stillCurrent,
}) async {
  final security = SecurityScope.maybeOf(context);
  if (security?.sealed == true ||
      ModalRoute.of(context)?.isCurrent != true ||
      stillCurrent?.call() == false) {
    return false;
  }
  final owner = AppServicesScope.maybeOf(context);
  final open = chapter != null
      ? null
      : preview
      ? owner?.openBookPreview
      : owner?.openBookWebView;
  final reading = ReadingScope.maybeOf(context);
  if (reading?.incognito == true) {
    notify(context, context.l10n.pluginPrivacy);
    return false;
  }
  final downloads = context
      .getInheritedWidgetOfExactType<DownloadScope>()
      ?.downloads;
  final registry = downloads?.registry;
  final Object? backend = registry?.repository;
  final _BookSite? site =
      !preview &&
          open == null &&
          registry != null &&
          backend is SourceBookSiteAccess
      ? (
          target: target,
          chapter: chapter,
          registry: registry,
          shown: registry.find(target.sourceId),
          backend: backend,
        )
      : null;
  if (open == null && site == null) {
    notify(context, context.l10n.bookWebUnsupported);
    return false;
  }
  final session = security?.coverSession;
  final adultLocked = security?.session.adultLocked;
  bool active() =>
      security?.sealed != true &&
      security?.coverSession == session &&
      security?.session.adultLocked == adultLocked &&
      reading?.incognito != true &&
      stillCurrent?.call() != false;
  var committed = false;
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _BookWebPage(
        title: title,
        open: open == null ? null : () => open(target),
        preview: preview,
        site: site,
        active: (context) =>
            active() &&
            identical(AppServicesScope.maybeOf(context), owner) &&
            identical(SecurityScope.maybeOf(context), security) &&
            identical(ReadingScope.maybeOf(context), reading) &&
            identical(
              context
                  .dependOnInheritedWidgetOfExactType<DownloadScope>()
                  ?.downloads,
              downloads,
            ),
        committed: () {
          committed = true;
          onCommitted();
        },
      ),
    ),
  );
  // Continue on a plain visit only closes the browser. It is never approval
  // to apply a capture, alter a chapter list or move a reader's position.
  return committed && saved == true && active();
}

class _BookWebPage extends StatefulWidget {
  const _BookWebPage({
    required this.title,
    required this.open,
    required this.preview,
    required this.site,
    required this.active,
    required this.committed,
  });
  final String title;
  final Future<BookWebView> Function()? open;
  final bool preview;
  final _BookSite? site;
  final bool Function(BuildContext) active;
  final VoidCallback committed;

  @override
  State<_BookWebPage> createState() => _BookWebPageState();
}

class _BookWebPageState extends State<_BookWebPage> {
  BookWebView? _web;
  Widget? _surface;
  SourceIssue? _issue;
  bool _closed = false;
  bool _opening = false;
  bool _presenting = false;
  bool _showFetch = false;
  String? _approvedOrigin;
  bool _navigating = false;
  String? _menuPage;
  BookPageAction? _action;
  BookPageReview? _review;
  int _request = 0;
  bool _applying = false;
  StreamController<void>? _siteChanges;
  StreamSubscription<void>? _installationChanges;
  InstalledSource? _selected;

  bool get _active =>
      mounted &&
      !_closed &&
      widget.active(context) &&
      (_presenting || ModalRoute.of(context)?.isCurrent == true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active) unawaited(_open());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_active) _close();
  }

  void _close({bool notifying = false}) {
    _closed = true;
    _request++;
    final changes = _siteChanges;
    _siteChanges = null;
    if (changes != null) {
      changes.add(null);
      unawaited(changes.close());
    }
    unawaited(_installationChanges?.cancel());
    _installationChanges = null;
    final web = _web;
    _web = null;
    _surface = null;
    _menuPage = null;
    _review = null;
    if (web == null) return;
    web.removeListener(_changed);
    // A notifier cannot dispose itself inside its own delivery.
    if (notifying) {
      scheduleMicrotask(web.dispose);
    } else {
      web.dispose();
    }
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  Future<void> _open() async {
    if (!_active || _opening || _surface != null) return;
    _opening = true;
    if (_issue != null) setState(() => _issue = null);
    try {
      if (widget.site case final site?) {
        await _openSite(site);
        return;
      }
      final web = await widget.open!();
      if (!_active) {
        web.dispose();
        return;
      }
      if ((web is BookSnapshotView) != widget.preview) {
        web.dispose();
        throw const SourceFailure(SourceIssue.nativeVerification);
      }
      _display(web);
    } catch (error) {
      if (_active) setState(() => _issue = SourceFailure.reason(error));
    } finally {
      _opening = false;
    }
  }

  void _display(BookWebView web, {bool captured = false}) {
    web.addListener(_changed);
    setState(() {
      _web = web;
      _approvedOrigin = web.value.approvedOrigin;
      _showFetch = captured;
      // A progress update must not rebuild the native browser.
      _surface = Builder(builder: web.build);
    });
  }

  Future<WebViewChallengeSolution?> _capture(
    Uri url,
    bool Function() current,
    Stream<void> changes,
  ) async {
    if (!current() || _presenting) return null;
    _presenting = true;
    try {
      return await Navigator.of(context).push<WebViewChallengeSolution?>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => WebViewChallengePage.publicPage(
            url: url,
            current: current,
            changes: changes,
          ),
        ),
      );
    } finally {
      _presenting = false;
    }
  }

  Future<void> _openSite(_BookSite site) async {
    final registry = site.registry;
    final target = site.target;
    await registry.load();
    if (!mounted || !_active) return;
    final entry = registry.find(target.sourceId);
    if (entry == null || !entry.enabled || entry.source.extractorOnly) {
      throw const SourceFailure(SourceIssue.disabled);
    }
    // A retry cannot silently adopt a replacement module or a new grant.
    final shown = _selected ?? site.shown;
    if (shown != null && !identical(shown, entry)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    _selected = entry;
    final url = site.chapter?.url ?? target.bookUrl;
    try {
      if (url.hasFragment ||
          url.authority.contains('@') ||
          sourceUrl(url.toString()) != url ||
          !entry.source.effectiveOrigins.contains(url.origin)) {
        throw const SourceFailure(SourceIssue.origin);
      }
    } on FormatException {
      throw const SourceFailure(SourceIssue.origin);
    }

    final changes = _siteChanges ??= StreamController<void>.broadcast(
      sync: true,
    );
    bool current() =>
        _active && identical(registry.find(target.sourceId), entry);
    _installationChanges ??= registry.changes.listen((_) {
      if (mounted && !_closed && !current()) setState(_close);
    });
    final backend = site.backend;
    final labels = sourceSiteLabels(context);
    final SiteVisit visit;
    ({PublicBookPagePort port, PublicBookPage page})? result;
    if (backend is SourcePageSiteAccess) {
      visit = await (backend as SourcePageSiteAccess).visitPage(
        entry.source,
        url,
        book: target,
        chapterIndex: site.chapter?.index,
        labels: labels,
        current: current,
        changes: changes.stream,
        fetch: site.chapter != null
            ? null
            : (
                label: context.l10n.bookWebActions,
                open: () => _capture(url, current, changes.stream),
                received: (port, page) => result = (port: port, page: page),
              ),
      );
    } else {
      if (site.chapter != null) {
        throw const SourceFailure(SourceIssue.nativeVerification);
      }
      visit = await backend.visitBookSite(
        entry.source,
        target,
        labels: labels,
        current: current,
        changes: changes.stream,
      );
    }
    if (result case final fetched?) {
      if (!mounted ||
          !current() ||
          visit != SiteVisit.completed ||
          fetched.page.origin != url.origin) {
        await fetched.port.close(fetched.page.sessionId);
        if (mounted && current()) {
          throw const SourceFailure(SourceIssue.changed);
        }
        return;
      }
      final view = await fetchedBookPage(fetched.port, target, fetched.page);
      if (!mounted || !current()) {
        view.dispose();
        return;
      }
      _display(view, captured: true);
      return;
    }
    if (!mounted || !current()) return;
    if (visit != SiteVisit.nativeBrowser) {
      // The server already presented the isolated WebView2 window.
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _surface = WebViewChallengePage.site(
        origin: url,
        current: current,
        changes: changes.stream,
      );
    });
  }

  String? get _readyPage {
    final status = _web?.value;
    if (status == null ||
        status.loading ||
        _navigating ||
        status.approvedOrigin.isEmpty ||
        status.currentOrigin != status.approvedOrigin ||
        status.pageId?.isNotEmpty != true ||
        status.actions.isEmpty) {
      return null;
    }
    return status.pageId;
  }

  void _changed() {
    if (!_active) return;
    if (_web!.value.approvedOrigin != _approvedOrigin ||
        (_applying && !_current(_request))) {
      setState(() => _close(notifying: true));
      return;
    }
    if (_showFetch && _readyPage != null) {
      _showFetch = false;
      _fetch();
      return;
    }
    if (_menuPage != null &&
        (_menuPage != _readyPage ||
            (_action != null && !_web!.value.actions.contains(_action)))) {
      _dismiss();
      return;
    }
    setState(() {});
  }

  void _failure(Object error) {
    if (!_active) return;
    final issue = SourceFailure.reason(error);
    if (issue == SourceIssue.pageUnavailable ||
        (_web is BookSnapshotView && issue == SourceIssue.changed)) {
      setState(_close);
      return;
    }
    notify(
      context,
      issue == SourceIssue.nativeVerification
          ? context.l10n.bookWebUnsupported
          : issue.label(context.l10n),
    );
  }

  Future<void> _navigate(BookWebCommand command) async {
    final web = _web;
    if (web == null || !_active || _navigating || _menuPage != null) return;
    setState(() => _navigating = true);
    try {
      await web.navigate(command);
    } catch (error) {
      _failure(error);
    } finally {
      if (_active) setState(() => _navigating = false);
    }
  }

  void _fetch() {
    if (!_active || _menuPage != null || _applying) return;
    final page = _readyPage;
    if (page == null) {
      final status = _web!.value;
      notify(
        context,
        status.loading
            ? context.l10n.bookWebWait
            : context.l10n.bookWebUnavailable,
      );
      return;
    }
    setState(() => _menuPage = page);
  }

  void _dismiss() {
    final discard = _review;
    _request++;
    setState(() {
      _menuPage = null;
      _review = null;
      _action = null;
    });
    if (discard != null) _discard(discard);
  }

  void _discard(BookPageReview review) {
    // Closing a session has already invalidated its outstanding receipts.
    final web = _web;
    if (web != null) Future.sync(() => web.discard(review.receipt)).ignore();
  }

  bool _current(int request) =>
      _active &&
      request == _request &&
      _menuPage != null &&
      _readyPage == _menuPage &&
      _web!.value.actions.contains(_action);

  Future<void> _prepare(BookPageAction action) async {
    final page = _menuPage;
    if (page == null ||
        _action != null ||
        !_active ||
        page != _readyPage ||
        !_web!.value.actions.contains(action)) {
      return;
    }
    final request = ++_request;
    setState(() => _action = action);
    try {
      final review = await _web!.prepare(action, page);
      if (!_current(request)) {
        _discard(review);
        return;
      }
      setState(() => _review = review);
    } catch (error) {
      if (!_current(request)) return;
      _dismiss();
      _failure(error);
    }
  }

  Future<void> _apply() async {
    final review = _review;
    final request = _request;
    if (review == null || _applying || !_current(request)) return;
    final committed = widget.committed;
    setState(() => _applying = true);
    try {
      await _web!.apply(_action!, _menuPage!, review.receipt);
    } catch (error) {
      if (!_current(request)) return;
      _applying = false;
      _dismiss();
      _failure(error);
      return;
    }
    committed();
    if (mounted && _current(request)) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.site != null && _surface != null && _web == null) {
      return _surface!;
    }
    final labels = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final value = _web?.value;
    final snapshot = _web is BookSnapshotView;
    final menu = _menuPage != null;
    final unsupported = _issue == SourceIssue.nativeVerification;
    return PopScope<bool>(
      canPop: !menu,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && menu && !_applying) _dismiss();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (!_applying) unawaited(Navigator.of(context).maybePop());
          },
        },
        child: Stack(
          children: [
            ExcludeFocus(
              excluding: menu,
              child: Scaffold(
                body: SafeArea(
                  child: Column(
                    children: [
                      _Toolbar(
                        title: widget.title,
                        status: value,
                        snapshot: snapshot,
                        saved: widget.preview,
                        navigate: _navigating || _applying ? null : _navigate,
                      ),
                      if (value?.loading == true ||
                          (value == null && _issue == null && !_closed))
                        LinearProgressIndicator(
                          value: value?.progress,
                          semanticsLabel: labels.safeVerifyLoading,
                        ),
                      Expanded(
                        child:
                            _surface ??
                            Center(
                              child: SingleChildScrollView(
                                child: SourceMessage(
                                  _closed
                                      ? labels.bookWebClosed
                                      : unsupported
                                      ? labels.bookWebUnsupported
                                      : _issue?.label(labels) ??
                                            labels.safeVerifyLoading,
                                  icon: Icons.language_rounded,
                                  retry: !_closed && _issue?.canRetry == true
                                      ? _open
                                      : null,
                                ),
                              ),
                            ),
                      ),
                    ],
                  ),
                ),
                floatingActionButton:
                    value == null || (snapshot && _readyPage == null)
                    ? null
                    : FloatingActionButton(
                        heroTag: null,
                        shape: const CircleBorder(),
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                        tooltip: labels.bookWebActions,
                        onPressed: _fetch,
                        child: const Icon(Icons.bookmark_add_outlined),
                      ),
              ),
            ),
            if (menu) ...[
              ModalBarrier(
                dismissible: !_applying,
                onDismiss: _dismiss,
                semanticsLabel: labels.cancel,
              ),
              FocusScope(
                autofocus: true,
                child: _FetchCard(
                  current: widget.title,
                  status: value!,
                  action: _action,
                  review: _review,
                  applying: _applying,
                  cancel: _dismiss,
                  choose: _prepare,
                  apply: _apply,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.title,
    required this.status,
    required this.snapshot,
    required this.saved,
    required this.navigate,
  });

  final String title;
  final BookWebStatus? status;
  final bool snapshot;
  final bool saved;
  final ValueChanged<BookWebCommand>? navigate;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final web = status;
    final narrow =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(16) > 20;
    final address = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: Space.pill,
        color: theme.colorScheme.surfaceContainerHigh,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.sm,
        ),
        child: web == null || web.currentOrigin.isEmpty
            ? MetadataLabel(title)
            : Tooltip(
                message: web.currentOrigin,
                child: Text(
                  web.currentOrigin,
                  textDirection: TextDirection.ltr,
                  overflow: TextOverflow.ellipsis,
                  maxLines: snapshot ? 2 : 1,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
      ),
    );
    Widget button(
      String label,
      IconData icon,
      BookWebCommand command, {
      bool enabled = true,
    }) => IconButton(
      tooltip: label,
      color: command == BookWebCommand.stop ? theme.colorScheme.error : null,
      onPressed: !enabled || navigate == null ? null : () => navigate!(command),
      icon: Icon(icon),
    );
    return Padding(
      padding: const EdgeInsets.all(Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: labels.close,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
              if (!snapshot && web != null) ...[
                button(
                  labels.back,
                  Icons.arrow_back_rounded,
                  BookWebCommand.back,
                  enabled: web.canBack,
                ),
                button(
                  labels.bookWebForward,
                  Icons.arrow_forward_rounded,
                  BookWebCommand.forward,
                  enabled: web.canForward,
                ),
              ],
              if (snapshot || !narrow || web == null)
                Expanded(child: address)
              else
                const Spacer(),
              if (!snapshot && web != null)
                web.loading
                    ? button(
                        labels.stop,
                        Icons.close_rounded,
                        BookWebCommand.stop,
                      )
                    : button(
                        labels.safeVerifyReload,
                        Icons.refresh_rounded,
                        BookWebCommand.reload,
                      ),
            ],
          ),
          if (saved)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md),
              child: Text(
                labels.bookWebSnapshot,
                style: theme.textTheme.bodySmall,
              ),
            )
          else if (!snapshot && narrow && web != null)
            address,
        ],
      ),
    );
  }
}

class _FetchCard extends StatelessWidget {
  const _FetchCard({
    required this.current,
    required this.status,
    required this.action,
    required this.review,
    required this.applying,
    required this.cancel,
    required this.choose,
    required this.apply,
  });

  final String current;
  final BookWebStatus status;
  final BookPageAction? action;
  final BookPageReview? review;
  final bool applying;
  final VoidCallback cancel;
  final ValueChanged<BookPageAction> choose;
  final VoidCallback apply;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final preview = review;
    final details = action == BookPageAction.details;
    final busy = (action != null && preview == null) || applying;
    final body = ListTileTheme.merge(
      contentPadding: EdgeInsets.zero,
      minLeadingWidth: Space.xl,
      horizontalTitleGap: Space.md,
      iconColor: theme.colorScheme.primary,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                preview == null
                    ? labels.bookWebActions
                    : details
                    ? labels.bookWebReviewDetails
                    : labels.bookWebReviewChapters,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: Space.sm),
            MetadataLabel(current, maxLines: 2),
            Text(
              status.currentOrigin,
              textDirection: TextDirection.ltr,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: Space.md),
            if (busy)
              LinearProgressIndicator(semanticsLabel: labels.loading)
            else if (preview != null) ...[
              if (preview.title != current)
                MetadataLabel(
                  preview.title,
                  maxLines: 4,
                  style: theme.textTheme.titleSmall,
                ),
              if (details && preview.author.isNotEmpty)
                MetadataLabel(preview.author, maxLines: 3),
              if (details)
                if (labels.bookPublication(preview.publicationStatus)
                    case final state?)
                  MetadataLabel(state, maxLines: 3),
              if (!details) Text(labels.bookCount(preview.chapterCount)),
              const SizedBox(height: Space.md),
              FilledButton(onPressed: apply, child: Text(labels.apply)),
            ] else ...[
              if (status.actions.contains(BookPageAction.details))
                ActionTile(
                  icon: Icons.book_outlined,
                  title: labels.bookWebDetails,
                  subtitle: labels.bookWebDetailsHint,
                  onTap: () => choose(BookPageAction.details),
                ),
              if (status.actions.contains(BookPageAction.chapters))
                ActionTile(
                  icon: Icons.bookmark_add_outlined,
                  title: labels.bookWebChapters,
                  subtitle: labels.bookWebChaptersHint,
                  onTap: () => choose(BookPageAction.chapters),
                ),
            ],
          ],
        ),
      ),
    );
    return SafeArea(
      child: Dialog(
        alignment: Alignment.bottomCenter,
        backgroundColor: theme.colorScheme.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: theme.colorScheme.outlineVariant),
          borderRadius: Space.control,
        ),
        insetPadding: EdgeInsets.fromLTRB(
          Space.page,
          Space.md,
          Space.page,
          MediaQuery.sizeOf(context).height < 400 ? Space.md : 80,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: body),
            if (!applying) ...[
              const Divider(height: 1, indent: Space.lg, endIndent: Space.lg),
              TextButton(onPressed: cancel, child: Text(labels.cancel)),
            ],
          ],
        ),
      ),
    );
  }
}
