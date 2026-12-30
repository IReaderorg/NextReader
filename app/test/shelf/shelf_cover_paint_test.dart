import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/library/presentation/book_tile.dart';
import 'package:omnira/features/library/presentation/shelf_tile.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

const _ratio = 1.75;
const _surface = ValueKey('tile');
typedef _Frame = ({Rect bounds, int width, Uint32List pixels});

Future<_Frame> _paint(
  WidgetTester tester,
  Widget tile, {
  bool legacy = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: Material(
        child: Center(
          child: RepaintBoundary(
            key: _surface,
            child: SizedBox(width: 140, height: 280, child: tile),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(Image), findsNothing);
  final frame = find.ancestor(
    of: find.byType(MissingBookCover),
    matching: find.byType(ClipRRect),
  );
  final clip = tester.widget<ClipRRect>(frame);
  expect(clip.borderRadius, Space.book);
  expect(clip.clipBehavior, Clip.antiAlias);
  expect(frame, paintsExactlyCountTimes(#clipRRect, 1));
  expect(frame, paintsExactlyCountTimes(#clipPath, legacy ? 1 : 0));
  final surface = find.byKey(_surface);
  final bounds = tester.getRect(frame).shift(-tester.getTopLeft(surface));
  final target = tester.renderObject<RenderRepaintBoundary>(surface);
  final result = await tester.runAsync(() async {
    final image = await target.toImage(pixelRatio: _ratio);
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return (
        bounds: bounds,
        width: image.width,
        pixels: rgba.buffer.asUint32List(
          rgba.offsetInBytes,
          rgba.lengthInBytes ~/ 4,
        ),
      );
    } finally {
      image.dispose();
    }
  });
  return result!;
}

void main() {
  testWidgets('an empty cover shimmers once without moving its caption', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: _surface,
            child: SizedBox(
              width: 140,
              height: 210,
              child: Material(
                child: MissingBookCover(seed: 3, label: Text('Title')),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsNothing);
    final title = tester.getRect(find.text('Title'));
    final target = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_surface),
    );
    Future<Uint8List?> pixels() => tester.runAsync(() async {
      final image = await target.toImage();
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    });
    final start = (await pixels())!;
    expect(start.take(3), everyElement(inInclusiveRange(220, 240)));
    expect(start[0], start[1]);
    expect(start[1], start[2]);
    await tester.pump(const Duration(milliseconds: 600));
    final mid = (await pixels())!;
    final center = 4 * (105 * 140 + 70);
    expect(mid[center], greaterThan(start[center]));
    expect(mid[center], mid[center + 1]);
    expect(mid[center], mid[center + 2]);
    expect(tester.getRect(find.text('Title')), title);
    await tester.pump(const Duration(seconds: 2));
    expect(await pixels(), orderedEquals(start));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('pending and failed covers respect static loading in RTL', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final bytes = Completer<Uint8List?>();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ReadingScope(
          preferences: settings,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: BookArtwork(
                identity: 1,
                seed: 1,
                width: 54,
                load: () => bytes.future,
                missingLabel: const Text('قمر'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsNothing);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await settings.update(disableLoadingAnimations: true);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    bytes.completeError(StateError('unavailable'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(find.text('قمر'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion and E-Ink keep the cover still', (tester) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    for (final ink in [false, true]) {
      if (ink) await settings.update(palette: Palette.ink);
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingScope(
            preferences: settings,
            child: MediaQuery(
              data: MediaQueryData(disableAnimations: !ink),
              child: const MissingBookCover(seed: 4),
            ),
          ),
        ),
      );
      expect(find.byType(Image), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    }
  });

  testWidgets('one rounded frame paints the same shelf in all layouts', (
    tester,
  ) async {
    const book = Book(id: 3, title: 'T', author: 'A', count: 1);
    final library = PreviewLibrary(empty: true);
    for (final layout in ShelfLayout.values) {
      final label = layout == ShelfLayout.cover
          ? BookCaption(title: book.title, author: book.author, overlay: true)
          : null;
      Widget reference(Widget art) => BookTile(
        title: book.title,
        // The compact overlay shows just the title. Keep this pixel comparison
        // specific to the frame by using the same caption in all three paints.
        author: layout == ShelfLayout.compact ? '' : book.author,
        layout: layout,
        cover: art,
        badges: const SizedBox.shrink(),
        onTap: () {},
      );

      final old = await _paint(
        tester,
        reference(
          LayoutBuilder(
            builder: (_, box) => BookCover(
              book: book,
              library: library,
              width: box.maxWidth,
              missingLabel: label,
            ),
          ),
        ),
        legacy: true,
      );
      final single = await _paint(
        tester,
        reference(MissingBookCover(seed: book.id, label: label)),
      );
      final current = await _paint(
        tester,
        ShelfTile(
          book: book,
          library: library,
          layout: layout,
          view: ShelfView(
            overrides: const {
              ShelfDisplay.shortcut,
              ShelfDisplay.unread,
              ShelfDisplay.downloaded,
            },
          ),
          open: () {},
          resume: () {},
          onLongPress: () {},
        ),
      );
      final width = layout == ShelfLayout.list ? 54.0 : 140.0;
      final ratio = layout == ShelfLayout.compact
          ? Space.compactCoverRatio
          : Space.coverRatio;
      expect(
        tester.getSize(find.byType(MissingBookCover)),
        Size(width, width * ratio),
      );
      expect(current.bounds, old.bounds);
      expect(current.bounds, single.bounds);
      expect(current.pixels.length, old.pixels.length);
      expect(current.pixels.length, single.pixels.length);

      // Every pixel must equal the shared BookTile painted with raw artwork.
      // Applying coverage twice previously affected boundary samples, including
      // fractional straight edges. No other old-vs-new change is expected.
      final shape = Space.book.toRRect(current.bounds);
      final inner = shape.deflate(1 / _ratio);
      final outer = shape.inflate(1 / _ratio);
      for (var i = 0; i < current.pixels.length; i++) {
        if (current.pixels[i] != single.pixels[i]) {
          fail('Unexpected single-frame pixel in $layout at $i');
        }
        if (old.pixels[i] == current.pixels[i]) continue;
        final center = Offset(
          (i % current.width + .5) / _ratio,
          (i ~/ current.width + .5) / _ratio,
        );
        if (inner.contains(center) || !outer.contains(center)) {
          fail('Changed outside the antialiased boundary in $layout at $i');
        }
      }
    }
  });
}
