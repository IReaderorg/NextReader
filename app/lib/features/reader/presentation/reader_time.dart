import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Rebuild only this label on the next wall clock minute.
class ReaderTime extends StatefulWidget {
  const ReaderTime({super.key});
  @override
  State<ReaderTime> createState() => _ReaderTimeState();
}

class _ReaderTimeState extends State<ReaderTime> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    _timer = Timer(
      Duration(milliseconds: 60000 - now.second * 1000 - now.millisecond),
      () {
        if (!mounted) return;
        setState(() {});
        _schedule();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Text(TimeOfDay.now().format(context), key: const Key('reader-time'));
}
