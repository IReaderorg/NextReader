import 'dart:developer' show Timeline;

import 'package:flutter/widgets.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/main.dart' as app;

import '../fixtures.dart';
import '../usage_io.dart';
import 'clock.dart';
import 'fixture.dart';
import 'frames.dart';

Future<Map<String, Object?>> journey(
  Future<int> Function() nativeUs,
  Mark mark,
) async {
  final view = WidgetsBinding.instance.platformDispatcher.views.single;
  final frames = Frames(view);
  final clock = ProbeClock();
  Future<void> synchronize() async {
    final before = Timeline.now;
    final value = await nativeUs();
    clock.add(before, Timeline.now, value);
  }

  Future<Target> row([int? selected]) => frames.next<ChapterRow>(
    (row) =>
        row.open != null &&
        row.info.available &&
        !row.mapped &&
        row.info.title == passage(row.index) &&
        (selected == null || row.index == selected),
  );

  try {
    await synchronize();
    final shelf = frames.next<ShelfTile>(
      (tile) =>
          tile.book.author == author &&
          tile.book.title == shelfVolume(tile.book.id),
    );
    mark(Step.launch);
    await app.main();
    mark(Step.shelf);
    final card = await shelf;
    frames.check();
    final shelfFinish = await frames.raster(card);
    final id = (card.element.widget as ShelfTile).book.id;
    mark(Step.book);
    final chapter = row();
    final tapBook = frames.tap(card);
    var target = await chapter;
    final listFinish = await frames.raster(target);
    final index = (target.element.widget as ChapterRow).index;
    final expected = prefix(id, index);

    Future<({int first, int interactive})> read() async {
      mark(Step.read);
      bool body(ChapterBody part) => part.text.startsWith(expected);
      final displayed = frames.next<ChapterBody>(body, interactive: false);
      final ready = frames.next<ChapterBody>(body);
      final tap = frames.tap(target);
      final observed = await Future.wait([displayed, ready]);
      final first = await frames.raster(observed.first);
      final last = await frames.raster(observed.last);
      final element = observed.last.element;
      if (!element.mounted) throw StateError('lost content');
      mark(Step.back);
      final back = row(index);
      await Navigator.of(element).maybePop();
      target = await back;
      await frames.raster(target);
      return (
        first: clock.delta(tap, first),
        interactive: clock.delta(tap, last),
      );
    }

    final initial = await read();
    final reopened = await read();
    // Return to the shelf through the real routes before a warm relaunch.
    mark(Step.home);
    final home = frames.next<ShelfTile>((tile) => tile.book.id == id);
    final current = target.element;
    if (!current.mounted) throw StateError('lost row');
    await Navigator.of(current).maybePop();
    await frames.raster(await home);
    mark(Step.timing);
    for (var i = 0; i < 4; i++) {
      await synchronize();
    }
    frames.check();
    final usage = readUsage(0);
    return {
      'fixture': 1,
      'books': books,
      'chapters': books * perBook,
      'paragraphs': paragraphs,
      'widthPx': view.physicalSize.width.round(),
      'heightPx': view.physicalSize.height.round(),
      'pixelRatio': view.devicePixelRatio,
      'textScale': MediaQueryData.fromView(view).textScaler.scale(16) / 16,
      'displayHz': view.display.refreshRate,
      'clockBoundUs': clock.boundUs,
      'observerUs': frames.visitsUs,
      'firstFrameUs': clock.elapsed(frames.first),
      'shelfUs': clock.elapsed(shelfFinish),
      'bookUs': clock.delta(tapBook, listFinish),
      'chapterUs': initial.first,
      'interactiveUs': initial.interactive,
      'reopenUs': reopened.first,
      'reopenInteractiveUs': reopened.interactive,
      'rssBytes': usage.rss,
      'peakRssBytes': usage.peak,
    };
  } finally {
    frames.dispose();
  }
}
