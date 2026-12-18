import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';

/// ScrollPosition's linear animation is synchronized to the display. A
/// cancelled motion must never be mistaken for finishing a chapter.
final class ReaderAutoScroll extends ChangeNotifier {
  ReaderAutoScroll(this.scroll, this.settings, this.onEnd, {this.sectionEnd});
  final double? Function()? sectionEnd;

  final ScrollController scroll;
  final ReadingPreferences settings;
  final VoidCallback onEnd;
  bool running = false;
  bool available = false;
  int _request = 0;

  void report(ScrollMetrics metrics) {
    final next = metrics.maxScrollExtent > 0 && metrics.extentAfter > .5;
    if (available == next) return;
    available = next;
    if (!running) notifyListeners();
  }

  Future<void> start(double ratio) async {
    if (!scroll.hasClients) return;
    final pos = scroll.position;
    if (!pos.hasContentDimensions || pos.extentAfter <= .5) return;
    final limit = sectionEnd?.call();
    final end = limit?.clamp(0.0, pos.maxScrollExtent) ?? pos.maxScrollExtent;
    if (end - pos.pixels <= .01) return;
    final current = ++_request;
    running = true;
    notifyListeners();
    await pos.animateTo(
      end,
      duration: settings.readerOptions.scrollDuration(end - pos.pixels, ratio),
      curve: Curves.linear,
    );
    if (current != _request) return;
    running = false;
    notifyListeners();
    if (limit == null &&
        scroll.hasClients &&
        scroll.position == pos &&
        (pos.maxScrollExtent - end).abs() < .5 &&
        pos.extentAfter <= .5) {
      onEnd();
    }
  }

  void stop() {
    if (!running) return;
    ++_request;
    running = false;
    if (scroll.hasClients) scroll.jumpTo(scroll.offset);
    notifyListeners();
  }

  @override
  void dispose() {
    ++_request;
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
    child: NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        if (event.depth == 0) _report(event.metrics, moved: false);
        return false;
      },
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (event.depth == 0) _report(event.metrics, moved: true);
          return false;
        },
        child: child,
      ),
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
      void start() =>
          unawaited(controller.start(MediaQuery.devicePixelRatioOf(context)));
      void change(int value) {
        savePreference(
          context,
          () => settings.saveReaderOptions(
            settings.readerOptions.copyWith(scrollSpeed: value),
          ),
        );
        start();
      }

      if (!controller.running) {
        return Row(
          children: [
            Expanded(child: progress),
            if (controller.available)
              IconButton(
                tooltip: strings.autoScroll,
                onPressed: start,
                icon: const Icon(Icons.slow_motion_video_rounded),
              ),
          ],
        );
      }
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
            onPressed: speed < 8 ? () => change(speed + 1) : null,
            icon: const Icon(Icons.add_rounded),
          ),
          IconButton.filledTonal(
            key: const Key('reader-stop-scroll'),
            tooltip: strings.pause,
            onPressed: controller.stop,
            icon: const Icon(Icons.pause_rounded),
          ),
        ],
      );
    },
  );
}
