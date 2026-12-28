import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../settings.dart' show MiraAccessory;
import 'chapter_body.dart';
import 'motion_policy.dart';

export '../settings.dart' show MiraAccessory;

part 'mira_loading.dart';

enum MiraPose {
  waving,
  reading,
  celebrating,
  sleeping,
  loading,
  offline,
  confused,
  crowned,
}

/// Decorative, local artwork. The adjacent control or text owns semantics.
/// Only the Hub can supply an accessory checked against the current awards.
class Mira extends StatelessWidget {
  const Mira({
    super.key,
    required this.pose,
    this.size = 96,
    this.accessory = MiraAccessory.none,
    this.animate = true,
  }) : assert(size > 0 && size < double.infinity);

  final MiraPose pose;
  final double size;
  final MiraAccessory accessory;
  final bool animate;

  static const double minimumLoadingSize = 80;

  @override
  Widget build(BuildContext context) {
    final preferences = ReadingScope.maybeOf(context);
    if (preferences?.showMira == false) return const SizedBox.shrink();
    if (pose == MiraPose.loading &&
        animate &&
        size >= minimumLoadingSize &&
        activeMotion(context, loading: true)) {
      return _MiraLoading(size: size);
    }
    final celebrate =
        pose == MiraPose.celebrating && animate && activeMotion(context);
    final art = switch (pose) {
      MiraPose.celebrating when celebrate => 'burst',
      MiraPose.reading when accessory != MiraAccessory.none =>
        'reading_${accessory.name}',
      _ => pose.name,
    };
    return RepaintBoundary(
      child: _artwork(context, art, size, celebrate: celebrate),
    );
  }

  static Widget _artwork(
    BuildContext context,
    String art,
    double size, {
    bool celebrate = false,
  }) {
    // Bucket decode sizes so split-view resizing cannot fill the image cache
    // with a different bitmap on every frame. The burst runs just once.
    final pixels = size * MediaQuery.devicePixelRatioOf(context);
    final extent = pixels <= 128
        ? 128
        : pixels <= 208
        ? 208
        : celebrate || pixels <= 304
        ? 304
        : 412;
    return Image.asset(
      'assets/mira/$art.webp',
      width: size,
      height: size,
      fit: BoxFit.contain,
      cacheWidth: extent,
      filterQuality: FilterQuality.low,
      excludeFromSemantics: true,
      errorBuilder: (context, error, stack) => const SizedBox.shrink(),
    );
  }
}
