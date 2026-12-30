import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../../design/chapter_body.dart' show ReadingScope;
import '../../../../design/motion.dart' show LoadingSpinner;
import '../../../../design/theme.dart';
import '../../../../l10n/app_strings.dart';
import '../../../security/security_controller.dart';
import '../../domain/wasm_backend.dart' show SiteLabels;
import '../../domain/webview_handoff.dart';
import '../browser_toolbar.dart';
import '../shared.dart' show SourceMessage;
import 'challenge_session.dart';
import 'challenge_webview.dart';

SiteLabels sourceSiteLabels(BuildContext context) {
  final labels = MaterialLocalizations.of(context);
  final s = context.l10n;
  return (
    back: labels.backButtonTooltip,
    close: labels.closeButtonTooltip,
    reload: s.safeVerifyReload,
    confirm: s.continueAction,
    fetch: s.sourceFetchPage,
    consent: s.sourceSessionConsent,
  );
}

/// Legacy verification returns a rendered page. An approved sign-in uses
/// an isolated browser and hands off cookies only on explicit confirmation.
typedef ChallengeWebViewOpener = Future<ChallengeWebView> Function({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
  required bool render,
  required bool publicCapture,
});

class WebViewChallengePage extends StatefulWidget {
  const WebViewChallengePage({
    super.key,
    required this.request,
    required this.userAgent,
    this.openWebView,
    this.current,
    this.changes,
  }) : visitOnly = false,
       _bookCapture = false,
       chapterCapture = false;

  /// Only an explicit press on the selected public book can return content.
  /// No verification polling, account state or cookies participate.
  WebViewChallengePage.publicPage({
    super.key,
    required Uri url,
    this.chapterCapture = false,
    required this.current,
    required this.changes,
    this.openWebView,
  }) : request = WebViewChallengeRequest(url: url.toString()),
       userAgent = '',
       visitOnly = false,
       _bookCapture = true;

  /// A host-approved visit can start on a book page. Only the HTTPS origin
  /// is displayed, and the visit never returns cookies or rendered content.
  WebViewChallengePage.site({
    super.key,
    required Uri origin,
    required this.current,
    required this.changes,
    this.openWebView,
  }) : request = WebViewChallengeRequest(url: origin.toString()),
       userAgent = '',
       visitOnly = true,
       _bookCapture = false,
       chapterCapture = false;

  final WebViewChallengeRequest request;
  final String userAgent;
  final ChallengeWebViewOpener? openWebView;
  final bool visitOnly;
  final bool _bookCapture;
  final bool chapterCapture;
  bool get manualCapture => _bookCapture || request.renderedRead;
  final bool Function()? current;
  final Stream<void>? changes;

  @override
  State<WebViewChallengePage> createState() => _WebViewChallengePageState();
}

enum _BrowserIssue { unsupported, open, reload, capture }

class _WebViewChallengePageState extends State<WebViewChallengePage>
    with WidgetsBindingObserver {
  ModalRoute<dynamic>? _route;
  SecurityController? _security;
  int _revision = 0;
  int _document = 0;
  bool _retriedDocument = false;
  bool _retired = false;

  StreamSubscription<void>? _changes;
  String? _visit;
  Completer<void>? _androidFocus;
  bool _navigating = false;
  var _history = (back: false, forward: false);

  Future<void> _refreshHistory() async {
    final web = _webView;
    if (web is! ChallengeNavigation ||
        !(widget.manualCapture || widget.visitOnly)) {
      return;
    }
    final version = _document;
    var next = (back: false, forward: false);
    try {
      next = await (web as ChallengeNavigation).historyState();
    } catch (_) {
      // An unavailable browser must not leave stale navigation controls enabled.
    }
    if (mounted &&
        !_retired &&
        version == _document &&
        identical(web, _webView) &&
        next != _history) {
      setState(() => _history = next);
    }
  }

  bool get _isolated => widget.visitOnly || widget.request.sessionOnly;

  Uri? get _approvedStart {
    final request = widget.request;
    // A legacy sign-in must start clean. A reviewed verification page, like
    // a book visit, has already been bound to its exact URL by the host.
    return sessionLocation(
      request.url,
      approved: request.sessionOnly && request.apiOrigin == null
          ? null
          : Uri.tryParse(request.url),
    );
  }

  bool get _androidSession =>
      widget.openWebView == null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  bool get _active =>
      mounted &&
      !_retired &&
      widget.current?.call() != false &&
      _route?.isCurrent == true &&
      _security?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  // Back leaves a route mounted during its outgoing animation. Never let
  // its late browser callbacks read cookies or pop the route underneath.
  bool Function() _guard({bool sameDocument = true}) {
    final revision = _revision;
    final document = _document;
    final route = _route;
    final security = _security;
    final session = security?.coverSession;
    return () =>
        _active &&
        _revision == revision &&
        (!sameDocument || document == _document) &&
        identical(_route, route) &&
        identical(_security, security) &&
        security?.coverSession == session;
  }

  ChallengeWebView? _webView;
  _BrowserIssue? _problem;
  ({bool ready, String reason})? _status;
  Timer? _poll;
  Timer? _validity;
  Timer? _captureExpiry;
  bool _checking = false;
  bool _manualCheck = false;
  bool _finishing = false;
  bool _timedOut = false;
  DateTime _startedAt = DateTime.now();

  Duration get _timeout =>
      Duration(milliseconds: widget.request.timeoutMs ?? 180000);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.manualCapture) _captureExpiry = Timer(_timeout, _retire);
    _changes = widget.changes?.listen((_) {
      if (widget.current?.call() == false) _retire();
    });
    if (widget.current != null &&
        (_isolated || widget.manualCapture || _androidSession)) {
      // A cancelled foreground read may expose only a cancellation predicate.
      // Never poll the site or attempt to interact with a verification control.
      _validity = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (widget.current?.call() == false) _retire();
      });
    }
    if (_isolated || widget.manualCapture || _androidSession) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active) {
          unawaited(_open());
        } else {
          _retire();
        }
      });
    } else {
      unawaited(_open());
    }
  }

  @override
  void didUpdateWidget(WebViewChallengePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visitOnly != widget.visitOnly ||
        oldWidget.manualCapture != widget.manualCapture ||
        oldWidget.request.url != widget.request.url ||
        oldWidget.request.readScope != widget.request.readScope ||
        oldWidget.request.apiOrigin != widget.request.apiOrigin ||
        oldWidget.request.waitSelector != widget.request.waitSelector ||
        oldWidget.request.sessionOnly != widget.request.sessionOnly ||
        oldWidget.request.timeoutMs != widget.request.timeoutMs ||
        oldWidget.current != widget.current ||
        oldWidget.changes != widget.changes ||
        widget.current?.call() == false) {
      _retire();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final previous = _security;
    _route = ModalRoute.of(context);
    _security = SecurityScope.maybeOf(context);
    if (!_active && !_androidSession) _revision++;
    if ((_isolated || widget.manualCapture || widget.openWebView == null) &&
        (ReadingScope.maybeOf(context)?.incognito == true ||
            _route?.isCurrent != true ||
            previous != null && !identical(previous, _security) ||
            _security?.session.locked == true ||
            !_androidSession && _security?.sealed == true)) {
      _retire();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _wakeAndroid();
    } else if (!_androidSession) {
      _revision++;
    }
    if ((_isolated || widget.manualCapture || widget.openWebView == null) &&
        (state == AppLifecycleState.detached ||
            state == AppLifecycleState.paused ||
            _androidSession && state == AppLifecycleState.hidden)) {
      _retire();
    }
  }

  // Remove only this approval. Another route can already be on top.
  void _retire() {
    if (!mounted || _retired) return;
    _retired = true;
    _closeAndroid();
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _wakeAndroid() {
    final focus = _androidFocus;
    _androidFocus = null;
    focus?.complete();
  }

  void _closeAndroid() {
    _wakeAndroid();
    final visit = _visit;
    _visit = null;
    if (visit != null) unawaited(closeAndroidVisit(visit));
  }

  void _retryOpen() {
    if (_problem != _BrowserIssue.open) return;
    setState(() {
      _problem = null;
      _startedAt = DateTime.now();
    });
    unawaited(_open());
  }

  Future<void> _open() async {
    final session = _isolated;
    final current = _guard();
    try {
      if (session || widget.manualCapture || _androidSession) {
        final approved = _approvedStart;
        if (approved == null || approved.hasFragment) {
          throw UnsupportedError('source.webviewUnavailable');
        }
        if (!current()) {
          _retire();
          return;
        }
        if (_androidSession) {
          final s = context.l10n;
          final labels = sourceSiteLabels(context);
          final scheme = Theme.of(context).colorScheme;
          final toolbar = <String, Object>{
            'forward': s.bookWebForward,
            'chapter': widget.chapterCapture,
            'surface': scheme.surface.toARGB32(),
            'ink': scheme.onSurface.toARGB32(),
            'pill': scheme.surfaceContainerHigh.toARGB32(),
            'primary': scheme.primary.toARGB32(),
            'onPrimary': scheme.onPrimary.toARGB32(),
          };
          final visit = newAndroidVisit();
          _visit = visit;
          final Object? result = widget.visitOnly
              ? await openAndroidSite(
                  approved,
                  title: s.sourceOpenSite,
                  confirm: labels.confirm,
                  cancel: labels.close,
                  visit: visit,
                  back: labels.back,
                  reload: labels.reload,
                  toolbar: toolbar,
                )
              : await openAndroidSession(
                  approved,
                  title: widget.request.renderedRead
                      ? s.sourceOpenSite
                      : widget.manualCapture
                      ? s.bookWebsite
                      : session
                      ? s.sourceSessionConsent
                      : s.safeVerifyInstructions,
                  render: !session,
                  publicCapture: widget.manualCapture,
                  apiOrigin: widget.request.apiOrigin,
                  selector: widget.request.waitSelector,
                  userAgent: session || widget.manualCapture
                      ? null
                      : widget.userAgent,
                  confirm: widget.request.renderedRead
                      ? labels.fetch
                      : widget.manualCapture
                      ? (widget.chapterCapture
                            ? s.bookWebChapterContent
                            : s.bookWebActions)
                      : labels.confirm,
                  cancel: s.cancel,
                  visit: visit,
                  back: labels.back,
                  reload: labels.reload,
                  toolbar: toolbar,
                );
          _visit = null;
          if (!mounted || _retired) return;
          if (result == null || result == false) {
            _retire();
            return;
          }
          // The native dialog temporarily takes focus. Its reply can arrive
          // several frames before Flutter regains it. A real pause cancels it.
          if (WidgetsBinding.instance.lifecycleState ==
              AppLifecycleState.inactive) {
            final focus = _androidFocus = Completer<void>();
            final remaining =
                const Duration(minutes: 3) -
                DateTime.now().difference(_startedAt);
            await focus.future.timeout(remaining, onTimeout: _retire);
          }
          if (!mounted || !current()) {
            _retire();
            return;
          }
          if (widget.visitOnly) {
            Navigator.of(context).pop<bool>(result == true);
          } else {
            Navigator.of(context).pop<WebViewChallengeSolution?>(
              result as WebViewChallengeSolution?,
            );
          }
          return;
        }
      }
      void changed() {
        _document++;
        unawaited(_refreshHistory());
        _scheduleCheck();
      }

      final opener = widget.openWebView ?? openChallengeWebView;
      final web = await opener(
        url: widget.request.url,
        userAgent: widget.userAgent,
        onPageChanged: changed,
        render: !session,
        publicCapture: widget.manualCapture,
      );
      if (!mounted ||
          _retired ||
          _route?.isActive != true ||
          widget.current?.call() == false ||
          session && !current()) {
        web.dispose();
        if (mounted) _retire();
        return;
      }
      setState(() => _webView = web);
      if (session || widget.manualCapture) return;
      _poll = Timer.periodic(
        const Duration(milliseconds: 1000),
        (_) => _scheduleCheck(),
      );
      _scheduleCheck();
    } catch (error) {
      if (!mounted || _retired || _route?.isActive != true) return;
      setState(() {
        _problem = error is UnsupportedError
            ? _BrowserIssue.unsupported
            : _BrowserIssue.open;
      });
    }
  }

  void _scheduleCheck() {
    if (widget.current?.call() == false) {
      _retire();
      return;
    }
    if (_isolated ||
        (widget.manualCapture && !_manualCheck) ||
        !_active ||
        _checking ||
        _finishing ||
        _navigating) {
      return;
    }
    unawaited(_check());
  }

  void _proceed() {
    if (!_active || _finishing || _navigating || _webView == null) return;
    if (_isolated) {
      unawaited(_finish());
      return;
    }
    // A manual request can join the poll already in flight. It still needs
    // a fresh, ready document at the exact approved URL before any capture.
    _manualCheck = true;
    _scheduleCheck();
  }

  Future<void> _check() async {
    final web = _webView;
    if (web == null || _checking || _finishing || !mounted) return;
    final current = _guard();
    _checking = true;
    try {
      final status = await web.status(
        waitSelector: widget.request.waitSelector,
      );
      if (!current()) return;
      final ready =
          status.ready && requestedContentPage(widget.request.uri, status.url);
      setState(() {
        _status = (
          ready: ready,
          reason: status.ready && !ready ? 'waiting' : status.reason,
        );
        if (!ready && DateTime.now().difference(_startedAt) > _timeout) {
          _timedOut = true;
        }
      });
      if (widget.manualCapture && !ready) {
        setState(() => _problem = _BrowserIssue.capture);
      } else if (ready && (_manualCheck || (!_timedOut && _problem == null))) {
        await _finish();
      }
    } catch (_) {
      if (widget.manualCapture && current()) {
        setState(() => _problem = _BrowserIssue.capture);
      }
      // Transient script errors while the page navigates are ignored.
    } finally {
      _checking = false;
      _manualCheck = false;
    }
  }

  Future<void> _move({bool exitAtStart = true, bool forward = false}) async {
    if (!_active) return;
    if (_finishing) {
      _cancel();
      return;
    }
    if (_navigating) return;
    _document++;
    final current = _guard();
    final history = _webView;
    setState(() => _navigating = true);
    try {
      if (forward && history is ChallengeNavigation) {
        await (history as ChallengeNavigation).forward();
      } else if (history is ChallengeHistory &&
          await (history as ChallengeHistory).back()) {
        return;
      } else if (exitAtStart && current()) {
        _cancel();
      }
    } catch (_) {
      if (exitAtStart && current()) _cancel();
    } finally {
      if (mounted) setState(() => _navigating = false);
    }
  }

  Future<void> _reload() async {
    final web = _webView;
    if (web == null || !_active || _navigating || _finishing) return;
    _document++;
    final current = _guard();
    setState(() {
      _navigating = true;
      _timedOut = false;
      _retriedDocument = false;
      _status = null;
      _problem = null;
      _startedAt = DateTime.now();
    });
    try {
      await web.reload();
    } catch (_) {
      if (current()) setState(() => _problem = _BrowserIssue.reload);
    } finally {
      if (mounted) setState(() => _navigating = false);
    }
  }

  Future<void> _finish() async {
    final web = _webView;
    if (web == null || _finishing || _navigating || !_active) return;
    if (!_isolated && _status?.ready != true) return;
    final document = _document;
    final sameOperation = _guard(sameDocument: false);
    bool current() => document == _document && sameOperation();
    setState(() {
      _finishing = true;
      _problem = null;
    });
    try {
      if (widget.visitOnly) {
        final location = await web.currentUrl();
        if (!mounted || !current()) return;
        if (sessionLocation(location, approved: widget.request.uri) == null) {
          throw const FormatException();
        }
        Navigator.of(context).pop<bool>(true);
        return;
      }
      final approved = widget.request.sessionOnly ? _approvedStart! : null;
      final finalUrl = await web.currentUrl();
      if (!current()) return;
      if (approved == null
          ? !requestedContentPage(widget.request.uri, finalUrl)
          : sessionLocation(finalUrl, approved: approved) == null) {
        throw const FormatException();
      }
      final html = approved == null ? await web.documentHtml() : '';
      if (!current()) return;
      if (approved == null &&
          (html.length > 2 * 1024 * 1024 ||
              html.trim().isEmpty ||
              await web.currentUrl() != finalUrl)) {
        throw const FormatException();
      }
      if (!current()) return;
      final cookies = widget.manualCapture
          ? const <HarvestedCookie>[]
          : await web.cookies();
      if (!current() || await web.currentUrl() != finalUrl) return;
      if (!mounted || !current()) return;
      Navigator.of(context).pop(
        approved == null
            ? WebViewChallengeSolution(
                finalUrl: finalUrl,
                html: html,
                cookies: cookies,
              )
            : sessionResult(
                approved,
                finalUrl,
                cookies,
                apiOrigin: widget.request.apiOrigin,
              ),
      );
    } catch (_) {
      // Leave the existing manual retry available for failed captures.
    } finally {
      if (mounted && _route?.isActive == true) {
        // Never submit the previous document. Allow one fresh status poll
        // after navigation, but leave failures and interruptions to the user.
        final retry =
            !_isolated &&
            !widget.manualCapture &&
            !_retriedDocument &&
            document != _document &&
            sameOperation() &&
            DateTime.now().difference(_startedAt) < _timeout;
        setState(() {
          _finishing = false;
          if (retry) {
            _retriedDocument = true;
            _status = null;
          } else {
            _problem = _BrowserIssue.capture;
          }
        });
      }
    }
  }

  void _cancel() {
    if (_active) Navigator.of(context).pop();
  }

  String _statusText(AppStrings s) {
    if (_problem == _BrowserIssue.reload) return s.safeVerifyReloadFailed;
    if (_problem == _BrowserIssue.capture) {
      return widget.manualCapture
          ? s.sourceFetchPending
          : s.safeVerifyCaptureFailed;
    }
    if (_isolated) return s.sourceSessionConsent;
    if (_timedOut) return s.safeVerifyTimeout;
    return switch (_status?.reason) {
      'challenge' => s.safeVerifyChallenge,
      'waiting' => s.safeVerifyWaiting,
      'loading' => s.safeVerifyLoading,
      'ready' => s.safeVerifyReady,
      'error' => s.safeVerifyResponse,
      _ => s.safeVerifyOpening,
    };
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_changes?.cancel());
    _closeAndroid();
    _validity?.cancel();
    _captureExpiry?.cancel();
    _poll?.cancel();
    _webView?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final web = _webView;
    final s = context.l10n;
    if (_retired) return const SizedBox.shrink();
    final signingIn = widget.request.sessionOnly;
    final visiting = widget.visitOnly || widget.manualCapture;
    final labels = MaterialLocalizations.of(context);
    final unsupported = _problem == _BrowserIssue.unsupported;
    final busy = _finishing || _navigating;
    final proceed = FilledButton.icon(
      onPressed: web == null || busy ? null : _proceed,
      icon: Icon(
        widget.request.renderedRead
            ? Icons.file_download_outlined
            : widget.manualCapture
            ? Icons.bookmark_add_outlined
            : Icons.arrow_forward_rounded,
      ),
      label: Text(
        widget.request.renderedRead
            ? s.sourceFetchPage
            : widget.manualCapture
            ? (widget.chapterCapture
                  ? s.bookWebChapterContent
                  : s.bookWebActions)
            : s.continueAction,
      ),
    );
    final compact = visiting && web != null;
    final floatingFetch = compact && widget._bookCapture;
    final scaffold = Scaffold(
      floatingActionButton: floatingFetch && !busy
          ? widget.chapterCapture
                ? FloatingActionButton.extended(
                    heroTag: null,
                    onPressed: _proceed,
                    icon: const Icon(Icons.file_download_outlined),
                    label: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .58,
                      ),
                      child: Text(
                        s.bookWebChapterContent,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                : FloatingActionButton(
                    heroTag: null,
                    shape: const CircleBorder(),
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    tooltip: s.bookWebActions,
                    onPressed: _proceed,
                    child: const Icon(Icons.bookmark_add_outlined),
                  )
          : null,
      appBar: compact
          ? null
          : AppBar(
              leading: IconButton(
                tooltip: visiting
                    ? labels.closeButtonTooltip
                    : signingIn
                    ? s.cancel
                    : s.safeVerifyCancel,
                icon: const Icon(Icons.close_rounded),
                onPressed: _cancel,
              ),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget._bookCapture
                        ? s.bookWebsite
                        : visiting
                        ? s.sourceOpenSite
                        : signingIn
                        ? s.signIn
                        : s.safeVerifyTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (visiting || !_isolated && widget.request.host.isNotEmpty)
                    Text(
                      widget.request.uri.origin,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              actions: [
                if (web is ChallengeHistory)
                  IconButton(
                    tooltip: labels.backButtonTooltip,
                    icon: const BackButtonIcon(),
                    onPressed: busy ? null : () => _move(),
                  ),
                if (web != null)
                  IconButton(
                    tooltip: s.safeVerifyReload,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: busy ? null : _reload,
                  ),
              ],
            ),
      body: Column(
        children: [
          if (compact)
            SafeArea(
              bottom: false,
              child: BrowserToolbar(
                origin: widget.request.uri.origin,
                title: widget._bookCapture ? s.bookWebsite : s.sourceOpenSite,
                close: _cancel,
                history: web is ChallengeHistory,
                back: busy || web is ChallengeNavigation && !_history.back
                    ? null
                    : () => _move(exitAtStart: false),
                forward: busy || !_history.forward
                    ? null
                    : () => _move(exitAtStart: false, forward: true),
                refresh: true,
                reload: busy ? null : _reload,
              ),
            ),
          if (compact && busy)
            LinearProgressIndicator(semanticsLabel: s.safeVerifyLoading),
          if (web != null && (!visiting || _problem != null))
            Material(
              color: busy
                  ? theme.colorScheme.primaryContainer
                  : theme.colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.lg,
                  vertical: Space.sm,
                ),
                child: Row(
                  children: [
                    if (busy)
                      const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        Icons.verified_user_outlined,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        _statusText(s),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: busy
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: web != null
                ? web.build(context)
                : _problem == null
                ? const Center(child: LoadingSpinner.page())
                : Center(
                    child: SingleChildScrollView(
                      child: SourceMessage(
                        unsupported
                            ? s.safeVerifyNeedsBrowser
                            : s.safeVerifyOpenFailed,
                        icon: unsupported
                            ? Icons.open_in_browser_rounded
                            : Icons.error_outline,
                        retry: unsupported ? null : _retryOpen,
                      ),
                    ),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: floatingFetch || web == null && !unsupported
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  Space.md,
                ),
                child: (_isolated || widget.manualCapture) && !unsupported
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (signingIn)
                            Text(
                              widget.request.uri.origin,
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.center,
                            ),
                          if (widget.request.apiOrigin case final api?)
                            if (api != widget.request.uri.origin)
                              Text(
                                api,
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.center,
                              ),
                          if (signingIn && _problem != null)
                            Text(
                              s.sourceSessionConsent,
                              style: theme.textTheme.bodySmall,
                            ),
                          const SizedBox(height: Space.sm),
                          proceed,
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              unsupported
                                  ? s.safeVerifyNative
                                  : s.safeVerifyInstructions,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: Space.md),
                          if (!unsupported) proceed,
                        ],
                      ),
              ),
            ),
    );
    if (web is! ChallengeHistory) return scaffold;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(_move());
      },
      child: scaffold,
    );
  }
}
