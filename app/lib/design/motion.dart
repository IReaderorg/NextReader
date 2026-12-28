import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'chapter_body.dart';
import 'mira.dart';
import 'motion_policy.dart';

export 'motion_policy.dart' show activeMotion;

void triggerHaptic(BuildContext context, {bool heavy = false}) {
  if (ReadingScope.maybeOf(context)?.hapticsDisabled == true) return;
  unawaited(
    heavy ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick(),
  );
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
  const LoadingSpinner({super.key, this.strokeWidth = 4.0}) : _pageSize = null;

  /// One loading announcement and one visual for an otherwise empty page.
  /// Inline actions, dialogs and media overlays keep the compact indicator.
  const LoadingSpinner.page({
    super.key,
    double size = 160,
    this.strokeWidth = 4.0,
  }) : assert(size > 0 && size < double.infinity),
       _pageSize = size;

  final double strokeWidth;
  final double? _pageSize;

  @override
  Widget build(BuildContext context) {
    final animated = activeMotion(context, loading: true);
    final spinner = CircularProgressIndicator(
      value: animated ? null : 0.72,
      strokeWidth: strokeWidth,
    );
    final size = _pageSize;
    Widget indicator = animated ? RepaintBoundary(child: spinner) : spinner;
    if (size != null &&
        animated &&
        ReadingScope.maybeOf(context)?.showMira != false) {
      final compact = indicator;
      indicator = LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.biggest.shortestSide;
          final extent = available < size ? available : size;
          return Center(
            widthFactor: 1,
            heightFactor: 1,
            child: extent < Mira.minimumLoadingSize
                ? compact
                : Mira(pose: MiraPose.loading, size: extent),
          );
        },
      );
    }
    return Semantics(
      label: context.l10n.loading,
      excludeSemantics: !animated || size != null,
      child: indicator,
    );
  }
}
