import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/app_lock.dart';
import '../security_controller.dart';
import 'lock_issues.dart';
import 'secret_entry.dart';

/// Keep the navigator behind the lock on resume. A cold launch does not
/// construct the library until credentials and window flags are checked.
class PrivacyGate extends StatefulWidget {
  const PrivacyGate({super.key, required this.controller, required this.child});
  final SecurityController controller;
  final Widget child;
  @override
  State<PrivacyGate> createState() => _PrivacyGateState();
}

class _PrivacyGateState extends State<PrivacyGate> with WidgetsBindingObserver {
  bool _opened = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(widget.controller.load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(PrivacyGate old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      _opened = false;
      unawaited(widget.controller.load());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // Only lock/invalidate sessions on focus loss when app protection or
      // an unlocked adult lock is actually active; never cancel ordinary
      // browsing or book loading just because the user switched windows.
      if (widget.controller.profile.protected ||
          (widget.controller.profile.adultLock &&
              !widget.controller.session.adultLocked)) {
        FocusManager.instance.primaryFocus?.unfocus();
        widget.controller.background();
      }
    } else if (state == AppLifecycleState.resumed) {
      widget.controller.resume();
    }
  }

  @override
  Widget build(BuildContext context) => SecurityScope(
    controller: widget.controller,
    child: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final owner = widget.controller;
        if (!owner.sealed) _opened = true;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_opened)
              Offstage(
                offstage: owner.sealed,
                child: ExcludeFocus(
                  excluding: owner.sealed,
                  child: TickerMode(
                    enabled: !owner.sealed,
                    child: widget.child,
                  ),
                ),
              ),
            if (owner.sealed)
              HeroControllerScope.none(
                child: Navigator(
                  key: ValueKey((owner, owner.coverSession)),
                  onGenerateRoute: (settings) => MaterialPageRoute<void>(
                    settings: settings,
                    builder: (_) => const _LockScreen(),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _LockScreen extends StatefulWidget {
  const _LockScreen();
  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  final input = TextEditingController();
  LockIssue? error;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _submit(
    SecurityController controller,
    int session, {
    bool device = false,
  }) async {
    bool active() =>
        mounted &&
        controller.coverSession == session &&
        controller.ready &&
        !controller.obscured &&
        controller.session.locked &&
        identical(
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
          controller,
        ) &&
        ModalRoute.of(context)?.isCurrent == true;
    if (controller.busy || !active()) return;
    final auth = controller.session;
    final message = context.l10n.unlockApp;
    final value = device ? '' : input.text;
    FocusScope.of(context).unfocus();
    input.clear();
    setState(() => error = null);
    try {
      final success = await controller.run(
        () => device
            ? auth.unlockDevice(() => controller.authenticate(message))
            : auth.unlock(value),
      );
      if (success || !active()) return;
      setState(() => error = device ? LockIssue.device : LockIssue.wrongCode);
    } catch (failure) {
      if (active()) {
        setState(() => error = lockIssue(failure, fallback: LockIssue.verify));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = SecurityScope.maybeOf(context)!;
    final strings = context.l10n;
    final theme = Theme.of(context);
    final session = controller.coverSession;
    final credential = controller.ready ? controller.profile.credential : null;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(Space.xl),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      color: theme.colorScheme.primary,
                      size: 44,
                    ),
                    const SizedBox(height: Space.lg),
                    Semantics(
                      header: true,
                      child: Text(
                        strings.appHomeTitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: Space.xl),
                    if (controller.failed ||
                        !controller.ready && controller.screenUnavailable) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          controller.failed
                              ? strings.safeLockRead
                              : strings.safeLockCapture,
                        ),
                      ),
                      const SizedBox(height: Space.md),
                      FilledButton(
                        onPressed: () => controller.load(),
                        child: Text(strings.retry),
                      ),
                      if (controller.screenUnavailable)
                        TextButton(
                          onPressed: () =>
                              controller.load(acceptMissingProtection: true),
                          child: Text(strings.safeLockSkipCapture),
                        ),
                    ] else if (controller.obscured || !controller.ready) ...[
                      if (!controller.obscured) const LoadingBar(),
                    ] else if (credential != null) ...[
                      SecretEntry(
                        kind: credential.kind,
                        controller: input,
                        enabled: !controller.busy,
                        onSubmit: () => _submit(controller, session),
                      ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: Space.sm),
                          child: LockIssueText(
                            error!,
                            controller.session.attempts,
                          ),
                        ),
                      const SizedBox(height: Space.lg),
                      FilledButton(
                        onPressed: controller.busy
                            ? null
                            : () => _submit(controller, session),
                        child: Text(strings.unlockApp),
                      ),
                      if (controller.profile.deviceUnlock)
                        TextButton.icon(
                          onPressed: controller.busy
                              ? null
                              : () =>
                                    _submit(controller, session, device: true),
                          icon: const Icon(Icons.fingerprint),
                          label: Text(strings.authenticateWithBiometric),
                        ),
                      if (controller.busy) const LoadingBar(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
