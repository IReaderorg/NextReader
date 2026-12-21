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

class LoadingBar extends StatelessWidget {
  const LoadingBar({super.key, this.value});

  final double? value;

  @override
  Widget build(BuildContext context) {
    final isStatic =
        MediaQuery.disableAnimationsOf(context) ||
        (ReadingScope.maybeOf(context)?.staticLoading ?? false);
    return Semantics(
      label: context.l10n.loading,
      excludeSemantics: isStatic && value == null,
      child: LinearProgressIndicator(value: value ?? (isStatic ? 0.35 : null)),
    );
  }
}

class LoadingSpinner extends StatelessWidget {
  const LoadingSpinner({super.key, this.strokeWidth = 4.0});

  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    final isStatic =
        MediaQuery.disableAnimationsOf(context) ||
        (ReadingScope.maybeOf(context)?.staticLoading ?? false);
    return Semantics(
      label: context.l10n.loading,
      excludeSemantics: isStatic,
      child: CircularProgressIndicator(
        value: isStatic ? 0.72 : null,
        strokeWidth: strokeWidth,
      ),
    );
  }
}
