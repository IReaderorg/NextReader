import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/speech.dart';

// Native events reconstruct the deadline from remaining milliseconds. Small
// delivery differences should not rebuild the player on every spoken word.
bool sameSleepTimer(SpeechState a, SpeechState b) {
  if (a.minutes != b.minutes) return false;
  final before = a.sleepDeadline;
  final after = b.sleepDeadline;
  if (before == null || after == null) return before == after;
  return before.difference(after).inSeconds == 0;
}

typedef ChapterStopOption = ({
  bool enabled,
  ValueChanged<bool>? change,
  Listenable invalidated,
  bool Function() current,
});

/// Native playback owns the deadline. Only this label ticks while it is visible.
class SleepTimerTile extends StatefulWidget {
  const SleepTimerTile({
    super.key,
    required this.minutes,
    required this.deadline,
    required this.onChanged,
    this.now = DateTime.now,
    this.compact = false,
    this.chapterStop,
  }) : _isPicker = false;

  const SleepTimerTile._picker({
    required this.minutes,
    required this.deadline,
    required this.now,
    required this.chapterStop,
  }) : _isPicker = true,
       compact = false,
       onChanged = null;

  final int minutes;
  final bool _isPicker;
  final bool compact;
  final ChapterStopOption? chapterStop;
  final DateTime? deadline;
  final ValueChanged<int>? onChanged;
  final DateTime Function() now;

  @override
  State<SleepTimerTile> createState() => _SleepTimerTileState();
}

class _SleepTimerTileState extends State<SleepTimerTile>
    with WidgetsBindingObserver {
  Timer? _ticker;
  _DurationChoices? _choices;
  bool _visible = false;
  int _session = 0;
  bool _choosing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) ++_session;
    _sync();
    if (state == AppLifecycleState.resumed && _visible && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(SleepTimerTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final deadline = widget.deadline;
    if (!_visible ||
        deadline == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        !deadline.isAfter(widget.now())) {
      _ticker?.cancel();
      _ticker = null;
    } else {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (timer) {
        if (mounted && identical(_ticker, timer)) setState(_sync);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }

  String _remaining(DateTime now) {
    final deadline = widget.deadline;
    if (deadline == null) {
      return widget.minutes == 0
          ? context.l10n.off
          : context.l10n.communityMinutes(widget.minutes);
    }
    final milliseconds = deadline.difference(now).inMilliseconds;
    final seconds = (milliseconds.clamp(0, 7200000) + 999) ~/ 1000;
    return context.l10n.timerCountdown(seconds);
  }

  Future<void> _choose() async {
    final change = widget.onChanged;
    final session = _session;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        session == _session &&
        route?.isCurrent != false &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (_choosing || change == null || !current()) return;
    // Hold the original callback. The player may have advanced to a new
    // chapter and supplied another callback while the sheet was open.
    final stop = widget.compact ? widget.chapterStop : null;
    _choosing = true;
    try {
      final choice = await sheet<Object>(
        context,
        SleepTimerTile._picker(
          minutes: widget.minutes,
          deadline: widget.deadline,
          now: widget.now,
          chapterStop: stop,
        ),
      );
      if (!current() || widget.onChanged == null) return;
      if (choice is int) {
        change(choice);
      } else if (choice is bool && stop != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (current() && stop.current()) stop.change?.call(choice);
        });
      }
    } finally {
      _choosing = false;
    }
  }

  Widget _chapterSwitch(ChapterStopOption stop) => SwitchListTile.adaptive(
    contentPadding: EdgeInsets.zero,
    title: Text(context.l10n.listeningStopThisChapter),
    subtitle: Text(context.l10n.listeningStopThisChapterHint),
    value: stop.enabled,
    onChanged: stop.change == null
        ? null
        : widget._isPicker
        ? (value) {
            if (ModalRoute.isCurrentOf(context) == true && stop.current()) {
              Navigator.pop(context, value);
            }
          }
        : stop.change,
  );

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final now = widget.now();
    final expired = widget.deadline?.isAfter(now) == false;
    final active = !expired && (widget.minutes != 0 || widget.deadline != null);
    final remaining = expired ? labels.listeningTimerExpired : _remaining(now);
    final detail = active && widget.deadline == null
        ? labels.speechTimerMinutes(widget.minutes)
        : remaining;
    final status = active || expired
        ? labels.timerStatus(detail)
        : labels.sleepTimer;
    final timerIcon = expired
        ? Icons.timer_off_outlined
        : Icons.bedtime_outlined;
    final stop = widget.chapterStop;
    if (widget._isPicker) {
      // The clock changes every second. Reuse the duration chips and editor
      // until the selection or its expiry changes.
      final choices = _choices;
      if (choices == null ||
          choices.current != widget.minutes ||
          choices.expired != expired) {
        _choices = _DurationChoices(current: widget.minutes, expired: expired);
      }
      return SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              liveRegion: expired,
              child: Text(
                status,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (stop != null)
              ListenableBuilder(
                listenable: stop.invalidated,
                builder: (_, _) => stop.current()
                    ? _chapterSwitch(stop)
                    : const SizedBox.shrink(),
              ),
            const SizedBox(height: Space.md),
            _choices!,
          ],
        ),
      );
    }
    if (!widget.compact) {
      final timer = ActionTile(
        icon: timerIcon,
        title: labels.sleepTimer,
        subtitle: detail,
        onTap: widget.onChanged == null ? null : _choose,
      );
      if (stop == null) return timer;
      return Column(children: [timer, _chapterSwitch(stop)]);
    }
    final stopping = stop?.enabled == true;
    final icon = stopping ? Icons.stop_circle_outlined : timerIcon;
    return IconButton(
      tooltip: stopping ? labels.listeningChapterStopStatus(status) : status,
      onPressed: widget.onChanged == null ? null : _choose,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(Space.target),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.standard,
        foregroundColor: active || stopping
            ? Theme.of(context).colorScheme.primary
            : null,
      ),
      icon: active
          ? ExcludeSemantics(
              child: SizedBox.square(
                dimension: Space.target,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(stopping ? icon : Icons.bedtime_rounded, size: 20),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          remaining,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: IconTheme.of(context).color),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Icon(icon),
    );
  }
}

class _DurationChoices extends StatefulWidget {
  const _DurationChoices({required this.current, required this.expired});
  final int current;
  final bool expired;
  @override
  State<_DurationChoices> createState() => _DurationChoicesState();
}

class _DurationChoicesState extends State<_DurationChoices> {
  static const _minimum = 1;
  static const _maximum = 120;
  int? _custom;

  // Mobile keyboards may enter Arabic or Persian digits even in an English UI.
  static final _digits = RegExp('[0-9٠-٩۰-۹]');
  static final _localDigits = RegExp('[٠-٩۰-۹]');

  void _edit(String text) {
    final digits = text.replaceAllMapped(_localDigits, (match) {
      final code = match[0]!.codeUnitAt(0);
      final zero = code >= 0x06f0 ? 0x06f0 : 0x0660;
      return (code - zero).toString();
    });
    setState(() => _custom = int.tryParse(digits));
  }

  void _finish(int value) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    Navigator.pop(context, value);
  }

  void _submit() {
    final minutes = _custom;
    if (minutes != null && minutes >= _minimum && minutes <= _maximum) {
      _finish(minutes);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final durations = <int>{
      0,
      5,
      10,
      15,
      30,
      45,
      60,
      90,
      120,
      if (widget.current >= _minimum && widget.current <= _maximum)
        widget.current,
    }.toList()..sort();
    final valid =
        _custom != null && _custom! >= _minimum && _custom! <= _maximum;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            for (final value in durations)
              ChoiceChip(
                selected: value == (widget.expired ? 0 : widget.current),
                label: Text(
                  value == 0 ? labels.off : labels.communityMinutes(value),
                ),
                onSelected: (_) => _finish(value),
              ),
          ],
        ),
        const SizedBox(height: Space.md),
        TextField(
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: [
            FilteringTextInputFormatter.allow(_digits),
            LengthLimitingTextInputFormatter(3),
          ],
          decoration: InputDecoration(
            labelText: labels.timerRange(_minimum, _maximum),
            errorMaxLines: 3,
            errorText: _custom != null && !valid
                ? labels.timerInvalid(_minimum, _maximum)
                : null,
          ),
          onChanged: _edit,
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: Space.md),
        FilledButton(
          onPressed: valid ? _submit : null,
          child: Text(labels.confirm),
        ),
      ],
    );
  }
}
