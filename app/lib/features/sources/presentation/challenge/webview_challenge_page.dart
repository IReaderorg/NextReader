import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../design/theme.dart';
import '../../../../l10n/app_strings.dart';
import '../../../security/security_controller.dart';
import '../../domain/webview_handoff.dart';
import '../shared.dart' show SourceMessage;
import 'challenge_webview.dart';

/// Interactive verification screen for pages a WASM source requested through its
/// `webview_fetch` host import (Cloudflare/WAF interstitials or JS-rendered pages).
///
/// The embedded native browser (WebView2 on Windows, Android WebView on Android)
/// loads the URL the source asked for. Once the challenge clears, the rendered HTML
/// and the browser's cookies are returned to the caller, which feeds them to the Rust
/// source host and retries the operation.
typedef ChallengeWebViewOpener = Future<ChallengeWebView> Function({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
});

class WebViewChallengePage extends StatefulWidget {
  const WebViewChallengePage({
    super.key,
    required this.request,
    required this.userAgent,
    this.openWebView,
  });

  final WebViewChallengeRequest request;
  final String userAgent;
  final ChallengeWebViewOpener? openWebView;

  @override
  State<WebViewChallengePage> createState() => _WebViewChallengePageState();
}

enum _BrowserIssue { unsupported, open, reload, capture }

class _WebViewChallengePageState extends State<WebViewChallengePage>
    with WidgetsBindingObserver {
  ModalRoute<dynamic>? _route;
  SecurityController? _security;
  int _revision = 0;

  bool get _active =>
      mounted &&
      _route?.isCurrent == true &&
      _security?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  // Back leaves a route mounted during its outgoing animation. Never let
  // its late browser callbacks read cookies or pop the route underneath.
  bool Function() _guard() {
    final revision = _revision;
    final security = _security;
    final session = security?.coverSession;
    return () =>
        _active &&
        _revision == revision &&
        identical(_security, security) &&
        security?.coverSession == session;
  }

  ChallengeWebView? _webView;
  _BrowserIssue? _problem;
  ({bool ready, String reason})? _status;
  Timer? _poll;
  bool _checking = false;
  bool _finishing = false;
  bool _timedOut = false;
  DateTime _startedAt = DateTime.now();

  Duration get _timeout =>
      Duration(milliseconds: widget.request.timeoutMs ?? 180000);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _security = SecurityScope.maybeOf(context);
    if (!_active) _revision++;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _revision++;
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
    try {
      final opener = widget.openWebView ?? openChallengeWebView;
      final web = await opener(
        url: widget.request.url,
        userAgent: widget.userAgent,
        onPageChanged: _scheduleCheck,
      );
      if (!mounted || _route?.isActive != true) {
        web.dispose();
        return;
      }
      setState(() => _webView = web);
      _poll = Timer.periodic(
        const Duration(milliseconds: 1000),
        (_) => _scheduleCheck(),
      );
      _scheduleCheck();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is UnsupportedError
            ? _BrowserIssue.unsupported
            : _BrowserIssue.open;
      });
    }
  }

  void _scheduleCheck() {
    if (!_active || _checking || _finishing) return;
    _check();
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
      setState(() {
        _status = (ready: status.ready, reason: status.reason);
        if (!status.ready && DateTime.now().difference(_startedAt) > _timeout) {
          _timedOut = true;
        }
      });
      if (status.ready && !_timedOut && _problem == null) {
        await _finish();
      }
    } catch (_) {
      // Transient script errors while the page navigates are ignored.
    } finally {
      _checking = false;
    }
  }

  Future<void> _reload() async {
    setState(() {
      _timedOut = false;
      _status = null;
      _problem = null;
      _startedAt = DateTime.now();
    });
    try {
      await _webView?.reload();
    } catch (_) {
      if (mounted) setState(() => _problem = _BrowserIssue.reload);
    }
  }

  Future<void> _finish() async {
    final web = _webView;
    if (web == null || _finishing || !_active) return;
    final current = _guard();
    setState(() {
      _finishing = true;
      _problem = null;
    });
    try {
      final html = await web.documentHtml();
      if (!current()) return;
      if (html.trim().isEmpty) {
        throw StateError('The page has not loaded yet.');
      }
      final finalUrl = await web.currentUrl();
      if (!current()) return;
      final cookies = await web.cookies();
      if (!mounted || !current()) return;
      Navigator.of(context).pop(
        WebViewChallengeSolution(
          finalUrl: finalUrl,
          html: html,
          cookies: cookies,
        ),
      );
    } catch (_) {
      // Leave the existing manual retry available for failed captures.
    } finally {
      if (mounted && _route?.isActive == true) {
        setState(() {
          _finishing = false;
          _problem = _BrowserIssue.capture;
        });
      }
    }
  }

  void _cancel() {
    if (_active) Navigator.of(context).pop();
  }

  String _statusText(AppStrings s) {
    if (_problem == _BrowserIssue.reload) return s.safeVerifyReloadFailed;
    if (_problem == _BrowserIssue.capture) return s.safeVerifyCaptureFailed;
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
    _poll?.cancel();
    _webView?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final web = _webView;
    final s = context.l10n;
    final unsupported = _problem == _BrowserIssue.unsupported;
    final busy = _finishing || (_problem == null && _status?.ready == true);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: s.safeVerifyCancel,
          icon: const Icon(Icons.close_rounded),
          onPressed: _cancel,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s.safeVerifyTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (widget.request.host.isNotEmpty)
              Text(
                widget.request.host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: [
          if (web != null)
            IconButton(
              tooltip: s.safeVerifyReload,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _finishing ? null : _reload,
            ),
        ],
      ),
      body: Column(
        children: [
          if (web != null)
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
                ? const Center(child: CircularProgressIndicator())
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
      bottomNavigationBar: web == null && !unsupported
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
                child: Row(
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
                    if (!unsupported)
                      FilledButton.icon(
                        onPressed: web == null || _finishing ? null : _finish,
                        icon: const Icon(Icons.arrow_forward_rounded),
                        label: Text(s.continueAction),
                      ),
                  ],
                ),
              ),
            ),
    );
  }
}
