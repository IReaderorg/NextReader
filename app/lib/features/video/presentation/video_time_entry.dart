part of 'video_player_page.dart';

class _VideoTimeEntry extends StatefulWidget {
  const _VideoTimeEntry(this.sample);

  final Future<({int positionMs, int durationMs})> sample;

  @override
  State<_VideoTimeEntry> createState() => _VideoTimeEntryState();
}

class _VideoTimeEntryState extends State<_VideoTimeEntry> {
  List<String>? _parts;
  bool _invalid = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent || !route.isActive) return;
    // A different route took over. Don't revive this request when it returns.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _submit(int durationMs) {
    if (ModalRoute.isCurrentOf(context) != true) return;
    final parts = _parts!;
    final hours = positiveInteger(parts[0], allowZero: true);
    final minutes = positiveInteger(parts[1], allowZero: true);
    final seconds = positiveInteger(parts[2], allowZero: true);
    if (hours != null &&
        hours <= durationMs ~/ Duration.millisecondsPerHour &&
        minutes != null &&
        minutes < 60 &&
        seconds != null &&
        seconds < 60) {
      final target = Duration(hours: hours, minutes: minutes, seconds: seconds);
      if (target.inMilliseconds <= durationMs) {
        Navigator.pop(context, target.inMilliseconds);
        return;
      }
    }
    setState(() => _invalid = true);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return FutureBuilder<({int positionMs, int durationMs})>(
      future: widget.sample,
      builder: (context, snapshot) {
        final sample = snapshot.data;
        final duration = sample?.durationMs ?? 0;
        final ready =
            sample != null && duration > 0 && sample.positionMs <= duration;
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(Space.lg),
          title: Text(s.listeningGoToTime),
          content: ready
              ? _fields(s, sample.positionMs, duration)
              : snapshot.connectionState == ConnectionState.done
              ? Text(s.listeningTimeUnavailable)
              : const LoadingBar(),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            if (ready)
              FilledButton(
                onPressed: () => _submit(duration),
                child: Text(s.listeningGoToTime),
              ),
          ],
        );
      },
    );
  }

  Widget _fields(AppStrings s, int positionMs, int durationMs) {
    final time = Duration(milliseconds: positionMs);
    final duration = playbackTime(s, durationMs);
    String digits(int value) {
      final text = s.formatNumber(value).padLeft(2, s.formatNumber(0));
      // Avoid grouping separators in very long recordings.
      return positiveInteger(text, allowZero: true) == value
          ? text
          : value.toString();
    }

    final parts = _parts ??= [
      digits(time.inHours),
      digits(time.inMinutes % 60),
      digits(time.inSeconds % 60),
    ];
    final labels = [
      s.listeningTimeHours,
      s.listeningTimeMinutes,
      s.listeningTimeSeconds,
    ];
    final stacked =
        MediaQuery.sizeOf(context).width < 400 ||
        MediaQuery.textScalerOf(context).scale(16) > 18;
    Widget field(int index) => TextFormField(
      initialValue: parts[index],
      autofocus: index == 0,
      keyboardType: TextInputType.number,
      textDirection: TextDirection.ltr,
      textInputAction: index == 2 ? TextInputAction.done : TextInputAction.next,
      decoration: InputDecoration(
        labelText: labels[index],
        helperText: s.tuningRange(
          s.formatNumber(0),
          s.formatNumber(
            index == 0 ? durationMs ~/ Duration.millisecondsPerHour : 59,
          ),
        ),
        helperMaxLines: 2,
      ),
      onChanged: (value) {
        parts[index] = value;
        if (_invalid) setState(() => _invalid = false);
      },
      onFieldSubmitted: index == 2 ? (_) => _submit(durationMs) : null,
    );
    return SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.listeningTimeDuration(duration)),
          const SizedBox(height: Space.md),
          if (stacked)
            Column(
              spacing: Space.sm,
              children: [for (var i = 0; i < 3; i++) field(i)],
            )
          else
            Row(
              spacing: Space.sm,
              children: [for (var i = 0; i < 3; i++) Expanded(child: field(i))],
            ),
          if (_invalid) ...[
            const SizedBox(height: Space.sm),
            Semantics(
              liveRegion: true,
              child: Text(
                s.listeningTimeRange(duration),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
