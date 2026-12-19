import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../l10n/feature_locale.dart';

Future<ValueNotifier<double>> _showReader(
  WidgetTester tester, {
  required double fraction,
  required String language,
}) async {
  final position = ValueNotifier(fraction);
  addTearDown(position.dispose);
  await tester.pumpWidget(
    localizedFeature(
      Scaffold(
        body: ReaderNavigationBar(
          index: 1,
          count: 3,
          progress: position,
          seek: (value) => position.value = value,
          previous: () {},
          next: () {},
          chapters: () {},
        ),
      ),
      language: language,
    ),
  );
  await tester.pumpAndSettle();
  return position;
}

void _expectProgress(String current, String up, String down) {
  expect(
    find.semantics.byValue(current).evaluate().single,
    isSemantics(
      value: current,
      increasedValue: up,
      decreasedValue: down,
      hasIncreaseAction: true,
      hasDecreaseAction: true,
    ),
  );
}

void main() {
  testWidgets(
    'Spanish progress announces both next values and seeks through semantics',
    (tester) async {
      final position = await _showReader(tester, fraction: .5, language: 'es');
      _expectProgress('50 %', '55 %', '45 %');
      tester.semantics.increase(find.semantics.byValue('50 %'));
      await tester.pumpAndSettle();
      expect(position.value, closeTo(.55, .00001));
      _expectProgress('55 %', '60 %', '50 %');
      tester.semantics.decrease(find.semantics.byValue('55 %'));
      await tester.pumpAndSettle();
      expect(position.value, closeTo(.5, .00001));
      _expectProgress('50 %', '55 %', '45 %');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Persian progress clamps announced values at the chapter boundaries',
    (tester) async {
      final position = await _showReader(tester, fraction: .98, language: 'fa');
      final context = tester.element(find.byKey(const Key('reader-progress')));
      expect(Directionality.of(context), TextDirection.rtl);
      final strings = context.l10n;
      String percent(int n) => '${strings.formatNumber(n)}٪';
      _expectProgress(percent(98), percent(100), percent(93));
      tester.semantics.increase(find.semantics.byValue(percent(98)));
      await tester.pumpAndSettle();
      expect(position.value, 1);
      position.value = .02;
      await tester.pumpAndSettle();
      _expectProgress(percent(2), percent(7), percent(0));
      tester.semantics.decrease(find.semantics.byValue(percent(2)));
      await tester.pumpAndSettle();
      expect(position.value, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
