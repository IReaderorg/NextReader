import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';

/// Back, Escape and the editor's close action all pass through maybePop.
/// A successful save still returns its typed result directly to the caller.
class StatisticsDraftGuard<T> extends StatefulWidget {
  const StatisticsDraftGuard({
    super.key,
    required this.dirty,
    required this.child,
    this.busy = false,
    this.savedResult,
  });

  final bool dirty;
  final bool busy;
  final Widget child;
  final T? savedResult;

  @override
  State<StatisticsDraftGuard<T>> createState() =>
      _StatisticsDraftGuardState<T>();
}

class _StatisticsDraftGuardState<T> extends State<StatisticsDraftGuard<T>> {
  bool _confirming = false;

  Future<void> _leave(bool popped, T? result) async {
    if (popped || _confirming || widget.busy || !widget.dirty) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    _confirming = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(context.l10n.providerDiscard),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.providerKeepEditing),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.readerLeaveUnsaved),
            ),
          ],
        ),
      );
      if (mounted && discard == true && !widget.busy && route.isCurrent) {
        Navigator.pop(context, result);
      }
    } finally {
      _confirming = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Saving may finish behind another route. Wait for this editor to be
    // current again, without dismissing the overlay or repeating the save.
    if (widget.savedResult != null && ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.savedResult != null &&
            ModalRoute.isCurrentOf(context) == true) {
          Navigator.pop<T>(context, widget.savedResult);
        }
      });
    }
    return PopScope<T>(
      canPop: !widget.busy && !widget.dirty,
      onPopInvokedWithResult: _leave,
      child: widget.child,
    );
  }
}
