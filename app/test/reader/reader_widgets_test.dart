import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_scrollbar.dart';
import 'package:nextreader/features/reader/presentation/reader_time.dart';

void main() {
  testWidgets('scrollbar track, thumb and display-only modes are distinct', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    Future<void> show(DragMode mode, {bool visible = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderScrollbar(
              controller: controller,
              options: ReaderOptions(showScrollbar: visible, dragMode: mode),
              child: SingleChildScrollView(
                controller: controller,
                child: const SizedBox(width: 500, height: 4800),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(DragMode.full);
    final grip = find.byKey(const Key('reader-scroll-grip'));
    expect(grip, findsOneWidget);
    await tester.tapAt(tester.getCenter(grip));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(500));
    controller.jumpTo(0);
    await show(DragMode.thumb);
    expect(tester.getSize(grip).height, lessThan(200));
    await tester.drag(grip, const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(300));
    await show(DragMode.disabled);
    expect(grip, findsNothing);
    expect(find.byType(RawScrollbar), findsOneWidget);
    await show(DragMode.full, visible: false);
    expect(find.byType(RawScrollbar), findsNothing);
  });

  testWidgets('the session indicator is monotonic and disposes its timer', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    int seconds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderTime(elapsed: () => Duration(seconds: seconds)),
        ),
      ),
    );
    seconds = 61;
    await tester.pump(const Duration(seconds: 1));
    String? elapsed() => tester.widget<Tooltip>(find.byType(Tooltip)).message;
    expect(elapsed(), '1:01');
    seconds = 3662;
    await tester.pump(const Duration(seconds: 1));
    expect(elapsed(), '1:01:02');
    await tester.pumpWidget(const SizedBox());
  });
}
