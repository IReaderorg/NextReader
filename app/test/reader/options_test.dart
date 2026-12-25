import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'continuous defaults leave volume keys alone and use font-relative margins',
    () {
      final settings = ReadingPreferences(null);
      final options = settings.readerOptions;
      expect(options.mode, ReadingMode.continuous);
      expect(options.transitions, isTrue);
      expect(options.volumeKeys, isFalse);
      expect(options.volume(up: true), isNull);
      expect(options.tap(.1), ReadingAction.controls);
      expect(settings.sideMargin, 18);
      expect(settings.verticalMargin, 14);
    },
  );

  test(
    'page taps have a 30/40/30 split with independent volume and tap inversion',
    () {
      const base = ReaderOptions(mode: ReadingMode.paged, volumeKeys: true);
      expect(base.tap(0), ReadingAction.backward);
      expect(base.tap(.3), ReadingAction.controls);
      expect(base.tap(.7), ReadingAction.controls);
      expect(base.tap(.701), ReadingAction.forward);
      expect(base.volume(up: false), ReadingAction.forward);
      final reversed = base.copyWith(invertTaps: true, invertVolume: true);
      expect(reversed.tap(.1), ReadingAction.forward);
      expect(reversed.volume(up: false), ReadingAction.backward);
      expect(
        reversed.copyWith(tapZones: false).tap(.1),
        ReadingAction.controls,
      );
    },
  );

  test(
    'reader navigation, margins and alignment persist together across restarts',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final first = ReadingPreferences(store);
      await first.saveReaderOptions(
        const ReaderOptions(
          mode: ReadingMode.paged,
          alignment: ProseAlignment.justify,
          margin: 30,
          verticalMargin: 36,
          volumeKeys: true,
          invertVolume: true,
          tapZones: false,
          invertTaps: true,
          transitions: false,
        ),
      );
      final restored = ReadingPreferences(store);
      expect(restored.readerOptions.encode(), first.readerOptions.encode());
      expect(restored.sideMargin, 30);
      expect(restored.verticalMargin, 36);
      await restored.saveReaderOptions(
        restored.readerOptions.copyWith(automaticMargins: true),
      );
      expect(restored.sideMargin, 18);
      expect(restored.verticalMargin, 14);
    },
  );

  test(
    'malformed saved data cannot intercept hardware input or break layout',
    () {
      for (final input in [
        null,
        '{',
        '[]',
        '{"volumeKeys":true,"mode":"x"}',
        'a' * 8193,
      ]) {
        expect(
          ReaderOptions.restore(input).encode(),
          const ReaderOptions().encode(),
        );
      }
      final invalid = const ReaderOptions(volumeKeys: true)
          .encode()
          .replaceFirst('"margin":null', '"margin":1000');
      expect(ReaderOptions.restore(invalid).volumeKeys, isFalse);
    },
  );

  test('the auto scroll overlay preserves its safe speed but never a running session', () {
    const base = ReaderOptions();
    expect(base.scrollSpeed, 1);
    expect(base.copyWith(scrollSpeed: 0).scrollSpeed, 1);
    expect(base.copyWith(scrollSpeed: 27).scrollSpeed, 20);
    final fast = base.copyWith(scrollSpeed: 4);
    expect(ReaderOptions.restore(fast.encode()).scrollSpeed, 4);
    expect(
      ReaderOptions.restore(
        fast.encode().replaceAll('"scrollSpeed":4', '"scrollSpeed":99'),
      ).scrollSpeed,
      1,
    );
    expect(fast.scrollDuration(100, 2), const Duration(milliseconds: 800));
  });
}
