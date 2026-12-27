import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/app_lock.dart';
import '../security_controller.dart';
import 'lock_issues.dart';
import 'secret_entry.dart';

bool _current(BuildContext context, SecurityController owner, int session) =>
    context.mounted &&
    !owner.sealed &&
    owner.coverSession == session &&
    identical(
      context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
      owner,
    ) &&
    ModalRoute.of(context)?.isCurrent != false;

class SecurityControls extends StatelessWidget {
  const SecurityControls({super.key});

  Future<void> _choose(
    BuildContext context,
    SecurityController controller,
  ) async {
    final session = controller.coverSession;
    if (controller.busy || !_current(context, controller, session)) return;
    final l = context.l10n;
    final kind = await showDialog<SecretKind>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l.lockMethod),
        children: [
          for (final method in SecretKind.values)
            ListTile(
              leading: Icon(
                method == SecretKind.pin
                    ? Icons.pin_outlined
                    : Icons.password_outlined,
              ),
              title: Text(method == SecretKind.pin ? l.usePin : l.usePassword),
              subtitle: Text(
                method == SecretKind.pin
                    ? l.protectWithPin
                    : l.protectWithPassword,
              ),
              onTap: () => Navigator.pop(dialog, method),
            ),
        ],
      ),
    );
    if (kind != null &&
        context.mounted &&
        _current(context, controller, session)) {
      await _change(context, controller, kind: kind);
    }
  }

  static Future<void> _change(
    BuildContext context,
    SecurityController controller, {
    SecretKind? kind,
    bool? device,
    _AdultAction? adult,
  }) async {
    final session = controller.coverSession;
    if (controller.busy || !_current(context, controller, session)) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CredentialDialog(
        owner: controller,
        session: session,
        kind: kind,
        device: device,
        adult: adult,
      ),
    );
  }

  String _delay(BuildContext context, LockDelay value) {
    final l = context.l10n;
    if (value == LockDelay.never) return l.lockNever;
    if (value == LockDelay.immediate) return l.lockAlways;
    return l.communityMinutes(value.time!.inMinutes);
  }

  Future<void> _save(
    BuildContext context,
    SecurityController owner,
    Future<void> Function() save,
  ) async {
    final session = owner.coverSession;
    if (owner.busy || !_current(context, owner, session)) return;
    try {
      await save();
    } catch (error) {
      if (context.mounted && _current(context, owner, session)) {
        notify(context, lockIssue(error).label(context.l10n));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = SecurityScope.maybeOf(context);
    if (controller == null || !controller.ready) return const SizedBox.shrink();
    final l = context.l10n;
    final profile = controller.profile;
    final lock = controller.session;
    final saving = controller.busy || controller.sealed;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l.appLock),
        SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.lock_outline),
              title: Text(l.enableAppLock),
              subtitle: Text(l.requireAuthenticationToOpenTheApp),
              value: profile.protected,
              onChanged: saving
                  ? null
                  : (value) => value
                        ? _choose(context, controller)
                        : _change(context, controller),
            ),
            if (profile.protected) ...[
              for (final kind in SecretKind.values)
                ActionTile(
                  icon: kind == SecretKind.pin
                      ? Icons.pin_outlined
                      : Icons.password_outlined,
                  title: kind == SecretKind.pin ? l.usePin : l.usePassword,
                  subtitle: kind == SecretKind.pin
                      ? l.protectWithPin
                      : l.protectWithPassword,
                  onTap: saving
                      ? null
                      : () => _change(context, controller, kind: kind),
                ),
              FutureBuilder<bool>(
                future: controller.deviceAvailable,
                builder: (_, available) =>
                    available.data == true || profile.deviceUnlock
                    ? SwitchListTile.adaptive(
                        secondary: const Icon(Icons.fingerprint),
                        title: Text(
                          windows ? l.safeWindowsHello : l.useBiometric,
                        ),
                        subtitle: Text(
                          windows
                              ? l.safeWindowsSignIn
                              : l.unlockWithFingerprintOrFace,
                        ),
                        value: profile.deviceUnlock,
                        onChanged: saving
                            ? null
                            : (value) =>
                                  _change(context, controller, device: value),
                      )
                    : const SizedBox.shrink(),
              ),
              ActionTile(
                icon: Icons.timer_outlined,
                title: l.lockAfterInactivity,
                subtitle: _delay(context, profile.delay),
                onTap: saving
                    ? null
                    : () async {
                        final session = controller.coverSession;
                        final result = await showDialog<LockDelay>(
                          context: context,
                          builder: (dialog) => SimpleDialog(
                            title: Text(l.lockAfterInactivity),
                            children: [
                              for (final choice in LockDelay.values)
                                ListTile(
                                  title: Text(_delay(dialog, choice)),
                                  selected: profile.delay == choice,
                                  trailing: choice == profile.delay
                                      ? const Icon(Icons.check)
                                      : null,
                                  onTap: () => Navigator.pop(dialog, choice),
                                ),
                            ],
                          ),
                        );
                        if (result != null &&
                            context.mounted &&
                            _current(context, controller, session)) {
                          await _save(
                            context,
                            controller,
                            () => controller.run(
                              () => lock.changePrivacy(delay: result),
                            ),
                          );
                        }
                      },
              ),
              ActionTile(
                icon: Icons.lock_clock_outlined,
                title: l.safeLockNow,
                onTap: saving ? null : controller.lockNow,
              ),
            ],
          ],
        ),
        const SizedBox(height: Space.lg),
        SectionHeader(l.privacy),
        SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.security_outlined),
              title: Text(l.secureScreen),
              subtitle: Text(l.blockScreenshotsAndScreenRecording),
              value: profile.secureScreen,
              onChanged: saving
                  ? null
                  : (value) => _save(
                      context,
                      controller,
                      () => controller.setScreen(value),
                    ),
            ),
            if (!profile.protected)
              ActionTile(
                icon: Icons.eighteen_up_rating_outlined,
                title: l.adultContentLock,
                subtitle: l.securityAdultSetup,
                onTap: saving ? null : () => _choose(context, controller),
              )
            else
              SwitchListTile.adaptive(
                secondary: const Icon(Icons.eighteen_up_rating_outlined),
                title: Text(l.adultContentLock),
                subtitle: Text(l.requireAuthenticationForAdultSources),
                value: profile.adultLock,
                onChanged: saving
                    ? null
                    : (value) => _change(
                        context,
                        controller,
                        adult: value
                            ? _AdultAction.enable
                            : _AdultAction.disable,
                      ),
              ),
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.blur_on_outlined),
              title: Text(l.hideContent),
              subtitle: Text(l.blurLibraryCoversUntilTapped),
              value: profile.hideCovers,
              onChanged: saving
                  ? null
                  : (value) => _save(
                      context,
                      controller,
                      () => controller.setHideCovers(value),
                    ),
            ),
          ],
        ),
        if (profile.adultLock)
          const Align(
            alignment: AlignmentDirectional.centerStart,
            child: AdultAccessButton(),
          ),
        const SizedBox(height: Space.lg),
        Card(
          child: ExpansionTile(
            leading: const Icon(Icons.shield_outlined),
            title: Text(l.securityGuideTitle),
            subtitle: Text(l.securityGuideSummary),
            childrenPadding: const EdgeInsets.all(Space.lg),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.securityGuideLock),
              const SizedBox(height: Space.md),
              Text(l.securityGuideCapture),
              const SizedBox(height: Space.md),
              Text(l.securityGuideArtwork),
              const SizedBox(height: Space.md),
              Text(l.securityGuideAdult),
            ],
          ),
        ),
        const SizedBox(height: Space.lg),
      ],
    );
  }
}

enum _AdultAction { enable, disable, unlock }

class AdultAccessButton extends StatelessWidget {
  const AdultAccessButton({super.key});

  @override
  Widget build(BuildContext context) {
    final owner = SecurityScope.maybeOf(context);
    if (owner == null || !owner.ready || !owner.profile.adultLock) {
      return const SizedBox.shrink();
    }
    final locked = owner.session.adultLocked;
    final l = context.l10n;
    return OutlinedButton.icon(
      icon: Icon(locked ? Icons.lock_open_outlined : Icons.lock_outline),
      label: Text(locked ? l.safeUnlockAdult : l.adultContentLock),
      onPressed: owner.busy || owner.sealed
          ? null
          : locked
          ? () => SecurityControls._change(
              context,
              owner,
              adult: _AdultAction.unlock,
            )
          : owner.lockAdult,
    );
  }
}

class _CredentialDialog extends StatefulWidget {
  const _CredentialDialog({
    required this.owner,
    required this.session,
    this.kind,
    this.device,
    this.adult,
  });
  final SecurityController owner;
  final int session;
  final SecretKind? kind;
  final bool? device;
  final _AdultAction? adult;
  @override
  State<_CredentialDialog> createState() => _CredentialDialogState();
}

enum _Validation { invalid, mismatch }

class _CredentialDialogState extends State<_CredentialDialog> {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirm = TextEditingController();
  final currentFocus = FocusNode();
  final nextFocus = FocusNode();
  final confirmFocus = FocusNode();
  bool saving = false;
  LockIssue? error;
  _Validation? validation;
  bool expired = false;

  bool get _active =>
      mounted &&
      !expired &&
      widget.owner.coverSession == widget.session &&
      !widget.owner.sealed &&
      ModalRoute.of(context)?.isCurrent == true;

  bool get disable =>
      widget.kind == null && widget.device == null && widget.adult == null;

  void _clear() {
    current.clear();
    next.clear();
    confirm.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = SecurityScope.maybeOf(context) ?? widget.owner;
    if (!expired &&
        (!identical(widget.owner, controller) ||
            controller.coverSession != widget.session ||
            controller.sealed)) {
      _expire();
    }
  }

  void _expire() {
    expired = true;
    saving = false;
    validation = null;
    error = LockIssue.changed;
    _clear();
  }

  @override
  void dispose() {
    current.dispose();
    next.dispose();
    confirm.dispose();
    currentFocus.dispose();
    nextFocus.dispose();
    confirmFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final owner = widget.owner;
    if (!_active || saving || owner.busy) return;
    final lock = owner.session;
    final kind = widget.kind;
    final l = context.l10n;
    if (kind != null) {
      final issue = !kind.accepts(next.text)
          ? _Validation.invalid
          : next.text != confirm.text
          ? _Validation.mismatch
          : null;
      if (issue != null) {
        _clear();
        (owner.profile.protected ? currentFocus : nextFocus).requestFocus();
        setState(() {
          error = null;
          validation = issue;
        });
        return;
      }
    }
    final code = current.text;
    final change = next.text;
    FocusScope.of(context).unfocus();
    _clear();
    setState(() {
      saving = true;
      validation = null;
      error = null;
    });
    try {
      await owner.run(() async {
        if (kind != null) {
          await lock.setSecret(kind, change, current: code);
        } else if (widget.adult case final adult?) {
          if (adult == _AdultAction.unlock) {
            await lock.unlockAdult(code);
          } else {
            await lock.setAdultLock(adult == _AdultAction.enable, code);
          }
        } else if (widget.device case final enabled?) {
          await lock.setDeviceUnlock(
            enabled,
            code,
            () => _active
                ? owner.authenticate(l.authenticateToConfirmChange)
                : Future.value(false),
          );
        } else {
          await lock.disable(code);
        }
      });
      if (!mounted || expired) return;
      if (_active) {
        Navigator.pop(context);
      } else {
        setState(_expire);
      }
    } catch (e) {
      if (!mounted || expired) return;
      if (!_active) {
        setState(_expire);
        return;
      }
      setState(() {
        saving = false;
        error = lockIssue(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind;
    final previous = expired ? null : widget.owner.profile.credential;
    final enabled = !saving && !expired && !widget.owner.busy;
    final l = context.l10n;
    return PopScope(
      canPop: !saving,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.sm,
        ),
        title: Text(
          widget.adult != null
              ? l.adultContentLock
              : kind == null
              ? l.authenticateToConfirmChange
              : kind == SecretKind.pin
              ? l.usePin
              : l.usePassword,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (previous != null) ...[
              SecretEntry(
                kind: previous.kind,
                controller: current,
                current: true,
                focusNode: currentFocus,
                enabled: enabled,
                nextFocus: kind == null ? null : nextFocus,
                onSubmit: kind == null ? _submit : null,
              ),
              const SizedBox(height: Space.lg),
            ],
            if (!expired && kind != null) ...[
              Text(
                kind == SecretKind.pin
                    ? l.enterPinToSecureApp
                    : l.enterAPasswordToSecure,
              ),
              const SizedBox(height: Space.lg),
              SecretEntry(
                kind: kind,
                controller: next,
                focusNode: nextFocus,
                nextFocus: confirmFocus,
                enabled: enabled,
              ),
              const SizedBox(height: Space.lg),
              SecretEntry(
                kind: kind,
                controller: confirm,
                focusNode: confirmFocus,
                confirm: true,
                enabled: enabled,
                onSubmit: _submit,
              ),
            ],
            if (validation case final issue?)
              Semantics(
                liveRegion: true,
                child: Text(
                  switch (issue) {
                    _Validation.invalid =>
                      kind == SecretKind.pin
                          ? l.enterPinToSecureApp
                          : l.enterAPasswordToSecure,
                    _Validation.mismatch =>
                      kind == SecretKind.pin
                          ? l.pinsDoNotMatch
                          : l.passwordsDoNotMatch,
                  },
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (error case final issue?)
              LockIssueText(issue, widget.owner.session.attempts),
            if (saving) const LoadingBar(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: saving
                ? null
                : () {
                    _clear();
                    Navigator.pop(context);
                  },
            child: Text(l.cancel),
          ),
          if (!expired)
            FilledButton(
              onPressed: enabled ? _submit : null,
              child: Text(
                widget.adult == _AdultAction.unlock
                    ? l.safeUnlockAdult
                    : disable
                    ? l.disable
                    : l.save,
              ),
            ),
        ],
      ),
    );
  }
}
