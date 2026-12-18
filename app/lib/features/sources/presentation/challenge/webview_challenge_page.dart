import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../design/theme.dart';
import '../../domain/webview_handoff.dart';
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

class _WebViewChallengePageState extends State<WebViewChallengePage> {
  ChallengeWebView? _webView;
  Object? _openError;
  ChallengePageStatus? _status;
  Timer? _poll;
  bool _checking = false;
  bool _finishing = false;
  bool _timedOut = false;
  bool _unsupported = false;
  late final DateTime _startedAt = DateTime.now();

  Duration get _timeout =>
      Duration(milliseconds: widget.request.timeoutMs ?? 180000);

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final opener = widget.openWebView ?? openChallengeWebView;
      final web = await opener(
        url: widget.request.url,
        userAgent: widget.userAgent,
        onPageChanged: _scheduleCheck,
      );
      if (!mounted) {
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
        _openError = error;
        _unsupported = error is UnsupportedError;
      });
    }
  }

  void _scheduleCheck() {
    if (!mounted || _checking || _finishing) return;
    _check();
  }

  Future<void> _check() async {
    final web = _webView;
    if (web == null || _checking || _finishing || !mounted) return;
    _checking = true;
    try {
      final status = await web.status(
        waitSelector: widget.request.waitSelector,
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        if (!status.ready && DateTime.now().difference(_startedAt) > _timeout) {
          _timedOut = true;
        }
      });
      if (status.ready && !_timedOut) {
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
    });
    try {
      await _webView?.reload();
    } catch (error) {
      if (mounted) setState(() => _openError = error);
    }
  }

  Future<void> _finish() async {
    final web = _webView;
    if (web == null || _finishing || !mounted) return;
    setState(() => _finishing = true);
    try {
      final html = await web.documentHtml();
      if (html.trim().isEmpty) {
        throw StateError('The page has not loaded yet.');
      }
      final finalUrl = await web.currentUrl();
      final cookies = await web.cookies();
      if (!mounted) return;
      Navigator.of(context).pop(
        WebViewChallengeSolution(
          finalUrl: finalUrl,
          html: html,
          cookies: cookies,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _finishing = false;
        _openError = error;
      });
    }
  }

  void _cancel() => Navigator.of(context).pop();

  String get _statusText {
    if (_timedOut) {
      return 'Still verifying? Reload the page or tap Continue once the site is visible.';
    }
    return switch (_status?.reason) {
      'challenge' =>
        'Checking your browser — complete any verification shown below.',
      'waiting' => 'Waiting for the page content to appear…',
      'loading' => 'Loading the page…',
      'ready' => 'Verified. Continuing…',
      'error' => 'Waiting for the page to respond…',
      _ => 'Opening ${widget.request.host}…',
    };
  }

  @override
  void dispose() {
    _poll?.cancel();
    _webView?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final web = _webView;
    final openError = _openError;
    final busy = _finishing || _status?.ready == true;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Cancel verification',
          icon: const Icon(Icons.close_rounded),
          onPressed: _cancel,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Verify you are human',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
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
          IconButton(
            tooltip: 'Reload page',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: web == null ? null : _reload,
          ),
        ],
      ),
      body: Column(
        children: [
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
                      _statusText,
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
            child: switch ((web, openError)) {
              (final ChallengeWebView view, _) => view.build(context),
              (null, final Object error) => _Problem(
                unsupported: _unsupported,
                message: error.toString(),
                url: widget.request.url,
              ),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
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
                  _unsupported
                      ? 'Verification is available in the Windows and Android apps.'
                      : 'Complete the check above. NextReader continues automatically when the site loads.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: Space.md),
              if (!_unsupported)
                FilledButton.icon(
                  onPressed: web == null || _finishing ? null : _finish,
                  icon: const Icon(Icons.arrow_forward_rounded),
                  label: const Text('Continue'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({
    required this.unsupported,
    required this.message,
    required this.url,
  });

  final bool unsupported;
  final String message;
  final String url;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              unsupported ? Icons.open_in_browser_rounded : Icons.error_outline,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: Space.md),
            Text(
              unsupported
                  ? 'Verification needs a native browser.'
                  : 'Could not open the verification browser.',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.sm),
            SelectableText(
              url,
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            if (!unsupported) ...[
              const SizedBox(height: Space.sm),
              Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
