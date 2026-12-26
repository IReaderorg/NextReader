import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Native playback owns the deadline. Only this label ticks while it is visible.
class SleepTimerTile extends StatefulWidget {
  const SleepTimerTile({
    super.key,
    required this.minutes,
    required this.deadline,
    required this.onChanged,
    this.now = DateTime.now,
    this.compact = false,
  }) : _isPicker = false;

  const SleepTimerTile._picker({
    required this.minutes,
    required this.deadline,
    required this.now,
  }) : _isPicker = true,
       compact = false,
       onChanged = null;

  final int minutes;
  final bool _isPicker;
  final bool compact;
  final DateTime? deadline;
  final ValueChanged<int>? onChanged;
  final DateTime Function() now;

  @override
  State<SleepTimerTile> createState() => _SleepTimerTileState();
}

class _SleepTimerTileState extends State<SleepTimerTile>
    with WidgetsBindingObserver {
  Timer? _ticker;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context) && ModalRoute.isCurrentOf(context) != false;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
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
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(_sync);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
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
    final minutes = await sheet<int>(
      context,
      SleepTimerTile._picker(
        minutes: widget.minutes,
        deadline: widget.deadline,
        now: widget.now,
      ),
    );
    if (mounted && minutes != null) widget.onChanged?.call(minutes);
  }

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
    final status = active || expired ? labels.timerStatus(detail) : labels.sleepTimer;
    final timerIcon = expired ? Icons.timer_off_outlined : Icons.bedtime_outlined;
    if (widget._isPicker) {
      return _DurationChoices(
        current: widget.minutes,
        expired: expired,
        heading: Semantics(
          header: true,
          liveRegion: expired,
          child: Text(status, style: Theme.of(context).textTheme.titleLarge),
        ),
      );
    }
    if (!widget.compact) {
      return ActionTile(
        icon: timerIcon,
        title: labels.sleepTimer,
        subtitle: detail,
        onTap: widget.onChanged == null ? null : _choose,
      );
    }
    return IconButton(
      tooltip: status,
      onPressed: widget.onChanged == null ? null : _choose,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(Space.target),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.standard,
        foregroundColor: active ? Theme.of(context).colorScheme.primary : null,
      ),
      icon: active
          ? ExcludeSemantics(
              child: SizedBox.square(
                dimension: Space.target,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.bedtime_rounded, size: 20),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          remaining,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: IconTheme.of(context).color,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Icon(timerIcon),
    );
  }
}

class _DurationChoices extends StatefulWidget {
  const _DurationChoices({
    required this.current,
    required this.expired,
    required this.heading,
  });
  final int current;
  final bool expired;
  final Widget heading;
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

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final durations = <int>{
      0, 5, 10, 15, 30, 45, 60, 90, 120,
      if (widget.current >= _minimum && widget.current <= _maximum)
        widget.current,
    }.toList()..sort();
    final valid =
        _custom != null && _custom! >= _minimum && _custom! <= _maximum;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          widget.heading,
          const SizedBox(height: Space.md),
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
                  onSelected: (_) => Navigator.pop(context, value),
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
            onSubmitted: (_) {
              if (valid) Navigator.pop(context, _custom);
            },
          ),
          const SizedBox(height: Space.md),
          FilledButton(
            onPressed: valid ? () => Navigator.pop(context, _custom) : null,
            child: Text(labels.confirm),
          ),
        ],
      ),
    );
  }
}
