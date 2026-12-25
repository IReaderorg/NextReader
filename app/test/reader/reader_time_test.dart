import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/reader_time.dart';

void main() {
  testWidgets('inactive and muted clocks resume from the current source', (
    tester,
  ) async {
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    var elapsed = const Duration(seconds: 7);
    var samples = 0;
    Duration read() {
      samples++;
      return elapsed;
    }

    Future<void> show({bool enabled = true, bool wall = false}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TickerMode(
                enabled: enabled,
                child: ReaderTime(elapsed: wall ? null : read),
              ),
            ),
          ),
        );
    String? label() => tester.widget<Tooltip>(find.byType(Tooltip)).message;

    await show();
    expect(label(), '0:07');
    final first = samples;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    elapsed = const Duration(minutes: 2, seconds: 3, milliseconds: 800);
    await tester.pump(const Duration(minutes: 3));
    expect(samples, first);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(label(), '2:03');
    elapsed = const Duration(minutes: 2, seconds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(label(), '2:04');

    await show(enabled: false);
    final muted = samples;
    elapsed = const Duration(hours: 1, seconds: 4);
    await tester.pump(const Duration(minutes: 2));
    await show(enabled: false, wall: true);
    await tester.pump(const Duration(minutes: 2));
    await show(enabled: false);
    expect(samples, muted);
    await show();
    expect(label(), '1:00:04');
    await show(wall: true);
    expect(find.byKey(const Key('reader-time')), findsOneWidget);
    final wall = samples;
    await tester.pump(const Duration(seconds: 2));
    expect(samples, wall);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a dialog stops the timer even when the chapter remains visible',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var seconds = 12;
      var samples = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderTime(
              elapsed: () {
                samples++;
                return Duration(seconds: seconds);
              },
            ),
          ),
        ),
      );
      final dialog = showDialog<void>(
        context: tester.element(find.byType(ReaderTime)),
        builder: (_) => const AlertDialog(content: Text('Dialog')),
      );
      await tester.pumpAndSettle();
      final covered = samples;
      seconds = 71;
      await tester.pump(const Duration(minutes: 1));
      expect(samples, covered);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await dialog;
      expect(tester.widget<Tooltip>(find.byType(Tooltip)).message, '1:11');
      await tester.pumpWidget(const SizedBox());
    },
  );
}
