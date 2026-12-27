import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/app_lock.dart';

extension LockIssueLabel on LockIssue {
  String label(AppStrings s, {Duration retry = Duration.zero}) {
    if ((this == LockIssue.current || this == LockIssue.wrongCode) &&
        retry > Duration.zero) {
      return s.safeLockRetry(
        (retry.inMicroseconds / Duration.microsecondsPerSecond).ceil(),
      );
    }
    return switch (this) {
      LockIssue.busy => s.safeLockBusy,
      LockIssue.credentialRequired => s.safeLockNeedsCode,
      LockIssue.device => s.safeLockDevice,
      LockIssue.changed => s.safeLockChanged,
      LockIssue.locked => s.safeLockFirst,
      LockIssue.current => s.safeLockCurrent,
      LockIssue.invalid => s.safeLockLength,
      LockIssue.capture => s.safeLockCapture,
      LockIssue.load => s.safeLockRead,
      LockIssue.save => s.safeLockSave,
      LockIssue.verify => s.safeLockVerify,
      LockIssue.create => s.safeLockCreate,
      LockIssue.wrongCode => s.safeLockWrong,
    };
  }
}

LockIssue lockIssue(Object error, {LockIssue fallback = LockIssue.save}) =>
    error is LockFailure ? error.issue : fallback;

/// Both the lock screen and confirmation dialog use the same retry clock.
/// Do not keep entered credentials, platform exceptions or translated text here.
class LockIssueText extends StatefulWidget {
  const LockIssueText(this.issue, this.session, {super.key});

  final LockIssue issue;
  final UnlockAttempts session;

  @override
  State<LockIssueText> createState() => _LockIssueTextState();
}

class _LockIssueTextState extends State<LockIssueText> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _watchRetry();
  }

  @override
  void didUpdateWidget(LockIssueText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _watchRetry();
  }

  void _watchRetry() {
    _timer?.cancel();
    if (widget.issue != LockIssue.current &&
        widget.issue != LockIssue.wrongCode) {
      return;
    }
    if (widget.session.retryIn <= Duration.zero) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (widget.session.retryIn <= Duration.zero) timer.cancel();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final retry = widget.session.retryIn;
    return Semantics(
      // A retry countdown should not interrupt the user every second.
      liveRegion: retry <= Duration.zero,
      child: Text(
        widget.issue.label(context.l10n, retry: retry),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}
