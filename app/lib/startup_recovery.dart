import 'package:material_ui/material_ui.dart';

import 'design/controls.dart';
import 'design/motion.dart';
import 'design/theme.dart';
import 'features/security/domain/app_lock.dart';
import 'features/security/presentation/lock_issues.dart';
import 'features/security/presentation/secret_entry.dart';
import 'l10n/app_strings.dart';
import 'platform/domain/secure_vault.dart';

class StartupRecovery extends StatefulWidget {
  const StartupRecovery({
    super.key,
    required this.retry,
    required this.profile,
  });
  final DesktopProfileUnavailable? Function() profile;
  final Future<Widget?> Function() retry;

  @override
  State<StartupRecovery> createState() => _StartupRecoveryState();
}

class _StartupRecoveryState extends State<StartupRecovery>
    with WidgetsBindingObserver {
  bool _busy = false;
  Widget? _reader;
  final _secret = TextEditingController();
  final _attempts = UnlockAttempts();
  LockIssue? _issue;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _revision++;
    _secret.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _secret.dispose();
    super.dispose();
  }

  Future<void> _unlock(DesktopUnlock unlock) async {
    if (_busy ||
        _reader != null ||
        _attempts.retryIn > Duration.zero ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final revision = _revision;
    final value = _secret.text;
    _secret.clear();
    setState(() {
      _issue = null;
      _busy = true;
    });
    try {
      final admit = await unlock(value);
      if (!mounted) return;
      if (admit == null) _attempts.record(false);
      if (revision != _revision) return;
      if (admit == null) {
        _issue = LockIssue.wrongCode;
        return;
      }
      // This only permits reading preferences. The app still starts behind
      // its own privacy gate with the current native lock.
      _attempts.record(true);
      admit();
      _reader = await widget.retry();
    } catch (_) {
      if (mounted && revision == _revision) _issue = LockIssue.verify;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _locked(BuildContext context, DesktopUnlock unlock) {
    final s = context.l10n;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.desktopBrowserLock,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: Space.lg),
              SecretEntry(
                kind: SecretKind.password,
                label: s.desktopBrowserSecret,
                controller: _secret,
                enabled: !_busy,
                onSubmit: () => _unlock(unlock),
              ),
              if (_issue != null) ...[
                const SizedBox(height: Space.sm),
                LockIssueText(_issue!, _attempts),
              ],
              const SizedBox(height: Space.md),
              FilledButton(
                onPressed: _busy ? null : () => _unlock(unlock),
                child: Text(s.unlockApp),
              ),
              if (_issue == LockIssue.verify)
                TextButton(
                  onPressed: _busy ? null : _retry,
                  child: Text(s.retry),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _retry() async {
    if (_busy || _reader != null) return;
    _secret.clear();
    setState(() {
      _busy = true;
      _issue = null;
    });
    final reader = await widget.retry();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _reader = reader;
    });
  }

  @override
  Widget build(BuildContext context) =>
      _reader ??
      MaterialApp(
        onGenerateTitle: (context) => context.l10n.appHomeTitle,
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        localeListResolutionCallback: AppStrings.resolve,
        debugShowCheckedModeBanner: false,
        theme: ReaderDesign.theme(
          Palette.system,
          MediaQuery.platformBrightnessOf(context),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: SafeArea(
              child: switch (widget.profile()?.unlock) {
                final unlock? => _locked(context, unlock),
                null when _busy => const Center(child: LoadingSpinner()),
                null => EmptyPanel(
                  title: context.l10n.shelfUnavailable,
                  message: widget.profile() != null
                      ? context.l10n.shelfDesktopBlocked
                      : context.l10n.shelfLoadFailed,
                  action: TextButton(
                    onPressed: _retry,
                    child: Text(context.l10n.retry),
                  ),
                ),
              },
            ),
          ),
        ),
      );
}
