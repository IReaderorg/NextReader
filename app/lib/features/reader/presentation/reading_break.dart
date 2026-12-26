import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../plugins/plugin_scope.dart';
import '../../security/security_controller.dart';

enum _Stage { reminder, snooze, resting }

/// Returns a one-time snooze in minutes, or null for a full new interval.
class ReadingBreakReminderDialog extends StatefulWidget {
  const ReadingBreakReminderDialog({
    super.key,
    required this.minutes,
    this.interval,
    this.session = 1,
    this.total = 0,
  });

  final int minutes;
  final PluginInterval? interval;
  final int session, total;

  @override
  State<ReadingBreakReminderDialog> createState() =>
      _ReadingBreakReminderDialogState();
}

class _ReadingBreakReminderDialogState
    extends State<ReadingBreakReminderDialog> {
  _Stage _stage = _Stage.reminder;
  int _seconds = 15;
  final _elapsed = WidgetsBinding.instance.samplingClock.stopwatch();
  int _duration = 15;
  Timer? _countdown;
  ModalRoute<dynamic>? _route;
  SecurityController? _security;
  bool _accessible = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _syncCountdown());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _security = SecurityScope.maybeOf(context);
    _accessible = MediaQuery.accessibleNavigationOf(context);
    _syncCountdown();
  }

  bool get _counting =>
      (widget.interval == null
          ? _stage == _Stage.reminder && !_accessible
          : _stage == _Stage.resting && _seconds > 0) &&
      _route?.isCurrent == true &&
      _security?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _syncCountdown() {
    if (!_counting) {
      _elapsed.stop();
      _countdown?.cancel();
      _countdown = null;
      return;
    }
    if (_countdown != null) return;
    // Measure visible time only. Keep partial seconds through a snooze
    // menu, security cover or app switch, even when timer delivery is late.
    _elapsed.start();
    final tick = Duration(seconds: _duration - _seconds + 1);
    _countdown = Timer(tick - _elapsed.elapsed, () {
      _countdown = null;
      if (!mounted || !_counting) {
        _elapsed.stop();
        return;
      }
      final remaining = (_duration - _elapsed.elapsed.inSeconds).clamp(
        0,
        _duration,
      );
      if (remaining == 0 && !_accessible) {
        _elapsed.stop();
        Navigator.of(context).pop();
        return;
      }
      if (_seconds != remaining) setState(() => _seconds = remaining);
      _syncCountdown();
    });
  }

  void _show(_Stage stage) {
    setState(() {
      _stage = stage;
      if (stage == _Stage.resting && widget.interval != null) {
        _elapsed.reset();
        _duration = Duration(minutes: widget.interval!.restMinutes).inSeconds;
        _seconds = _duration;
      }
    });
    _syncCountdown();
  }

  String _remaining(AppStrings s) {
    String digits(int value) =>
        s.formatNumber(value).padLeft(2, s.formatNumber(0));
    return '${digits(_seconds ~/ 60)}:${digits(_seconds % 60)}';
  }

  @override
  void dispose() {
    _elapsed.stop();
    _lifecycle.dispose();
    _countdown?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    if (_stage == _Stage.snooze) {
      return PopScope<int>(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _show(_Stage.reminder);
        },
        child: AlertDialog(
          scrollable: true,
          title: Text(s.readingBreakLater, textAlign: TextAlign.center),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s.readingBreakAgain, textAlign: TextAlign.center),
              const SizedBox(height: Space.md),
              for (final pair in const [
                [5, 10],
                [15, 30],
              ])
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: Space.sm,
                  children: [
                    for (final minutes in pair)
                      OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(minutes),
                        child: Text(s.communityMinutes(minutes)),
                      ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => _show(_Stage.reminder),
              child: Text(s.cancel),
            ),
          ],
        ),
      );
    }

    final reminder = _stage == _Stage.reminder;
    return AlertDialog(
      scrollable: true,
      icon: Icon(
        Icons.visibility_outlined,
        color: theme.colorScheme.primary,
        size: 48,
      ),
      title: Text(
        reminder ? s.readingBreakPrompt : s.readingBreakPaused,
        textAlign: TextAlign.center,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reminder) ...[
            Text(
              s.readingBreakElapsed(widget.minutes),
              style: theme.textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.sm),
          ],
          Text(s.readingBreakRest, textAlign: TextAlign.center),
          if (widget.interval case final interval?) ...[
            const SizedBox(height: Space.md),
            Text(
              s.pluginTimerCycle(widget.session, widget.total),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall,
            ),
            Text(
              reminder
                  ? s.pluginTimerInterval(
                      interval.focusMinutes,
                      interval.restMinutes,
                    )
                  : s.pluginTimerRest(_remaining(s)),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
          ] else if (reminder && !_accessible) ...[
            const SizedBox(height: Space.md),
            Text(
              s.readingBreakCountdown(_seconds),
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
      actions: [
        if (reminder) ...[
          OutlinedButton(
            onPressed: () => _show(_Stage.snooze),
            child: Text(s.readingBreakSnooze),
          ),
          OutlinedButton(
            onPressed: () => _show(_Stage.resting),
            child: Text(s.readingBreakTake),
          ),
        ],
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.continueReading),
        ),
      ],
    );
  }
}
