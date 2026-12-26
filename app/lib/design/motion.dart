import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'chapter_body.dart';

void triggerHaptic(BuildContext context, {bool heavy = false}) {
  if (ReadingScope.maybeOf(context)?.hapticsDisabled == true) return;
  unawaited(
    heavy ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick(),
  );
}

/// A non-opaque route can leave the underlying page's tickers enabled.
/// Don't run decorative transitions behind a picker or dialog.
bool activeMotion(BuildContext context, {bool loading = false}) {
  if (MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.valuesOf(context).enabled ||
      ModalRoute.isCurrentOf(context) == false) {
    return false;
  }
  final preferences = ReadingScope.maybeOf(context);
  return loading
      ? preferences?.staticLoading != true
      : preferences?.reduceMotion != true;
}

class LoadingBar extends StatelessWidget {
  const LoadingBar({super.key, this.value});

  final double? value;

  @override
  Widget build(BuildContext context) {
    final animated = value == null && activeMotion(context, loading: true);
    final bar = LinearProgressIndicator(
      value: value ?? (animated ? null : 0.35),
    );
    return Semantics(
      label: context.l10n.loading,
      excludeSemantics: !animated && value == null,
      child: animated ? RepaintBoundary(child: bar) : bar,
    );
  }
}

class LoadingSpinner extends StatelessWidget {
  const LoadingSpinner({super.key, this.strokeWidth = 4.0});

  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    final animated = activeMotion(context, loading: true);
    final spinner = CircularProgressIndicator(
      value: animated ? null : 0.72,
      strokeWidth: strokeWidth,
    );
    return Semantics(
      label: context.l10n.loading,
      excludeSemantics: !animated,
      child: animated ? RepaintBoundary(child: spinner) : spinner,
    );
  }
}
