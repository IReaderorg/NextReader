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

class _SleepTimerTileState extends State<SleepTimerTile> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(SleepTimerTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (widget.deadline == null) {
      _ticker?.cancel();
      _ticker = null;
    } else {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String get _remaining {
    final deadline = widget.deadline;
    if (deadline == null) {
      return widget.minutes == 0 ? context.l10n.off : '${widget.minutes} min';
    }
    final milliseconds = deadline.difference(widget.now()).inMilliseconds;
    final seconds = (milliseconds.clamp(0, 7200000) + 999) ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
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
              : '${context.l10n.sleepTimer} · $_remaining',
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
  int? _custom;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final valid = _custom != null && _custom! >= 1 && _custom! <= 120;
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
                  label: Text(value == 0 ? labels.off : '$value min'),
                  onSelected: (_) => Navigator.pop(context, value),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          TextField(
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(3),
            ],
            decoration: InputDecoration(
              labelText: '${labels.customMinutes} · 1–120',
              errorText: _custom != null && !valid
                  ? 'Choose 1–120 minutes.'
                  : null,
            ),
            onChanged: (v) => setState(() => _custom = int.tryParse(v)),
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
