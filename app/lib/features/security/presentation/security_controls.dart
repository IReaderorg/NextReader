import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/app_lock.dart';
import '../security_controller.dart';
import 'lock_issues.dart';
import 'secret_entry.dart';

class SecurityControls extends StatelessWidget {
  const SecurityControls({super.key});

  Future<void> _choose(
    BuildContext context,
    SecurityController controller,
  ) async {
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
    if (kind != null && context.mounted) {
      await _change(context, controller, kind: kind);
    }
  }

  Future<void> _change(
    BuildContext context,
    SecurityController controller, {
    SecretKind? kind,
    bool? device,
    _AdultAction? adult,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CredentialDialog(
      owner: controller,
      kind: kind,
      device: device,
      adult: adult,
    ),
  );

  String _delay(BuildContext context, LockDelay value) {
    final l = context.l10n;
    if (value == LockDelay.never) return l.lockNever;
    if (value == LockDelay.immediate) return l.lockAlways;
    return l.communityMinutes(value.time!.inMinutes);
  }

  Future<void> _save(BuildContext context, Future<void> operation) async {
    try {
      await operation;
    } catch (error) {
      if (context.mounted) {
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
    final saving = controller.busy;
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
                        if (result != null && context.mounted) {
                          await _save(
                            context,
                            controller.run(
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
                  : (value) => _save(context, controller.setScreen(value)),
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
                      controller.setHideCovers(value),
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
      onPressed: owner.busy
          ? null
          : locked
          ? () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) =>
                  _CredentialDialog(owner: owner, adult: _AdultAction.unlock),
            )
          : owner.lockAdult,
    );
  }
}

class _CredentialDialog extends StatefulWidget {
  const _CredentialDialog({
    required this.owner,
    this.kind,
    this.device,
    this.adult,
  });
  final SecurityController owner;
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
  bool saving = false;
  LockIssue? error;
  _Validation? validation;
  int? generation;
  bool get disable =>
      widget.kind == null && widget.device == null && widget.adult == null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = SecurityScope.maybeOf(context) ?? widget.owner;
    if (generation != null && generation != controller.coverSession) {
      error = null;
      validation = null;
      current.clear();
      next.clear();
      confirm.clear();
    }
    generation = controller.coverSession;
  }

  @override
  void dispose() {
    current.dispose();
    next.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (saving) return;
    final owner = widget.owner;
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
        setState(() {
          error = null;
          validation = issue;
        });
        return;
      }
    }
    setState(() {
      saving = true;
      validation = null;
      error = null;
    });
    try {
      final code = current.text;
      final change = next.text;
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
            () => owner.authenticate(l.authenticateToConfirmChange),
          );
        } else {
          await lock.disable(code);
        }
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = lockIssue(e);
          current.clear();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind;
    final previous = widget.owner.profile.credential;
    final l = context.l10n;
    return PopScope(
      canPop: !saving,
      child: AlertDialog(
        scrollable: true,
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
                enabled: !saving,
                onSubmit: kind == null ? _submit : null,
              ),
              const SizedBox(height: Space.lg),
            ],
            if (kind != null) ...[
              Text(
                kind == SecretKind.pin
                    ? l.enterPinToSecureApp
                    : l.enterAPasswordToSecure,
              ),
              const SizedBox(height: Space.lg),
              SecretEntry(kind: kind, controller: next, enabled: !saving),
              const SizedBox(height: Space.lg),
              SecretEntry(
                kind: kind,
                controller: confirm,
                confirm: true,
                enabled: !saving,
                onSubmit: _submit,
              ),
            ],
            if (validation case final issue?)
              Text(switch (issue) {
                _Validation.invalid =>
                  kind == SecretKind.pin
                      ? l.enterPinToSecureApp
                      : l.enterAPasswordToSecure,
                _Validation.mismatch =>
                  kind == SecretKind.pin
                      ? l.pinsDoNotMatch
                      : l.passwordsDoNotMatch,
              }, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (error case final issue?)
              LockIssueText(issue, widget.owner.session),
            if (saving) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: saving ? null : _submit,
            child: Text(
              widget.adult == _AdultAction.unlock
                  ? l.unlockApp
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
