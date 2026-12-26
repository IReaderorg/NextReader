import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../domain/reader_options.dart';
import 'reader_scrollbar.dart';

/// ScrollPosition's linear animation is synchronized to the display. A
/// cancelled motion must never be mistaken for finishing a chapter.
final class ReaderAutoScroll extends ChangeNotifier {
  ReaderAutoScroll(
    this.scroll,
    this.settings,
    this.onEnd, {
    this.sectionEnd,
    this.canRun,
  });
  final double? Function()? sectionEnd;
  final bool Function()? canRun;

  final ScrollController scroll;
  final ReadingPreferences settings;
  final VoidCallback onEnd;
  bool running = false;
  bool available = false;
  int _request = 0;
  int _speedChange = 0;
  ScrollPosition? _moving;

  void report(ScrollMetrics metrics) {
    final next = metrics.maxScrollExtent > 0 && metrics.extentAfter > .5;
    if (available == next) return;
    available = next;
    if (!running) notifyListeners();
  }

  Future<void> start(double ratio) async {
    if (canRun?.call() == false || scroll.positions.length != 1) return;
    final pos = scroll.position;
    if (!pos.hasContentDimensions || !pos.maxScrollExtent.isFinite ||
        pos.extentAfter <= .5) {
      return;
    }
    final limit = sectionEnd?.call();
    final end = limit?.clamp(0.0, pos.maxScrollExtent) ?? pos.maxScrollExtent;
    if (end - pos.pixels <= .01) return;
    final current = ++_request;
    _moving = pos;
    running = true;
    notifyListeners();
    if (current != _request) return;
    try {
      await pos.animateTo(
        end,
        duration: settings.readerOptions.scrollDuration(end - pos.pixels, ratio),
        curve: Curves.linear,
      );
    } finally {
      if (current == _request) {
        _moving = null;
        running = false;
        notifyListeners();
      }
    }
    if (current == _request &&
        limit == null &&
        canRun?.call() != false &&
        scroll.positions.length == 1 &&
        identical(scroll.position, pos) &&
        (pos.maxScrollExtent - end).abs() < .5 &&
        pos.extentAfter <= .5) {
      onEnd();
    }
  }

  void stop() {
    if (!running) return;
    ++_request;
    running = false;
    final pos = _moving;
    _moving = null;
    // Two chapter layouts may briefly share the controller. Only interrupt
    // the position that owns this animation.
    if (pos != null && scroll.positions.contains(pos) && pos.hasPixels) {
      pos.jumpTo(pos.pixels);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    ++_request;
    _moving = null;
    running = false;
    super.dispose();
  }
}

/// Observe each movement once for both scrolling modes. Neither nested
/// selection menus nor inner scrollables move the reader's progress.
class ReaderScrollEvents extends StatelessWidget {
  const ReaderScrollEvents({
    super.key,
    required this.controller,
    required this.child,
    this.onFraction,
    this.onViewport,
  }) : assert((onFraction == null) != (onViewport == null));

  final ReaderAutoScroll controller;
  final Widget child;
  final ValueChanged<double>? onFraction;
  final VoidCallback? onViewport;

  void _report(ScrollMetrics metrics, {required bool moved}) {
    controller.report(metrics);
    onViewport?.call();
    if (moved && metrics.maxScrollExtent > 0) {
      onFraction?.call(metrics.pixels / metrics.maxScrollExtent);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => controller.stop(),
    onPointerSignal: (_) => controller.stop(),
    child: ReaderScrollbar(
      controller: controller.scroll,
      options: controller.settings.readerOptions,
      onMetrics: _report,
      child: child,
    ),
  );
}

class AutomaticScrollBar extends StatelessWidget {
  const AutomaticScrollBar({
    super.key,
    required this.controller,
    required this.progress,
  });
  final ReaderAutoScroll controller;
  final Widget progress;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final strings = context.l10n;
      final settings = controller.settings;
      final speed = settings.readerOptions.scrollSpeed;
      Future<void> change(int value) async {
        final request = controller._request;
        final change = ++controller._speedChange;
        await savePreference(
          context,
          () => settings.saveReaderOptions(
            settings.readerOptions.copyWith(scrollSpeed: value),
          ),
        );
        if (!context.mounted || change != controller._speedChange ||
            request != controller._request ||
            !controller.running || settings.readerOptions.scrollSpeed != value) {
          return;
        }
        unawaited(controller.start(MediaQuery.devicePixelRatioOf(context)));
      }

      // Start and pause share one stable place in the bottom shortcut row.
      if (!controller.running) return progress;
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            key: const Key('reader-slower'),
            tooltip: strings.decreaseSpeed,
            onPressed: speed > 1 ? () => change(speed - 1) : null,
            icon: const Icon(Icons.remove_rounded),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Text(
                '${strings.speed} ${strings.formatNumber(speed)}',
                textAlign: TextAlign.center,
              ),
            ),
          ),
          IconButton(
            key: const Key('reader-faster'),
            tooltip: strings.increaseSpeed,
            onPressed: speed < ReaderOptions.maxScrollOffset
                ? () => change(speed + 1)
                : null,
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      );
    },
  );
}
