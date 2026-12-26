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
  });

  final int minutes;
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

  String get _remaining {
    final deadline = widget.deadline;
    if (deadline == null) {
      return widget.minutes == 0
          ? context.l10n.off
          : context.l10n.communityMinutes(widget.minutes);
    }
    final milliseconds = deadline.difference(widget.now()).inMilliseconds;
    final seconds = (milliseconds.clamp(0, 7200000) + 999) ~/ 1000;
    return context.l10n.timerCountdown(seconds);
  }

  Future<void> _choose() async {
    final minutes = await sheet<int>(
      context,
      _DurationChoices(current: widget.minutes),
    );
    if (mounted && minutes != null) widget.onChanged?.call(minutes);
  }

  @override
  Widget build(BuildContext context) => widget.compact
      ? IconButton(
          tooltip: widget.minutes == 0
              ? context.l10n.sleepTimer
              : context.l10n.timerStatus(_remaining),
          icon: Badge(
            isLabelVisible: widget.minutes != 0,
            label: Text(_remaining, textScaler: TextScaler.noScaling),
            offset: const Offset(-12, -6),
            child: const Icon(Icons.bedtime_outlined),
          ),
          onPressed: widget.onChanged == null ? null : _choose,
        )
      : ActionTile(
          icon: Icons.bedtime_outlined,
          title: context.l10n.sleepTimer,
          subtitle: _remaining,
          onTap: widget.onChanged == null ? null : _choose,
        );
}

class _DurationChoices extends StatefulWidget {
  const _DurationChoices({required this.current});
  final int current;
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
    final valid =
        _custom != null && _custom! >= _minimum && _custom! <= _maximum;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            labels.sleepTimer,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final value in const [0, 5, 10, 15, 30, 45, 60, 90, 120])
                ChoiceChip(
                  selected: value == widget.current,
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
            inputFormatters: [
              FilteringTextInputFormatter.allow(_digits),
              LengthLimitingTextInputFormatter(3),
            ],
            decoration: InputDecoration(
              labelText: labels.timerRange(_minimum, _maximum),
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
