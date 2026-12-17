import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/reader_tabs.dart';

void main() {
  testWidgets(
    'ReaderTabs follows the default controller and keeps the shelf indicator contract',
    (tester) async {
      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DefaultTabController(
              length: 2,
              child: Column(
                children: [
                  ReaderTabs(
                    tabs: const [
                      Tab(text: 'Latest'),
                      Tab(text: 'Popular'),
                    ],
                    onTap: (index) => selected = index,
                  ),
                  const Expanded(
                    child: TabBarView(
                      children: [Text('New'), Text('Popular books')],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final bar = tester.widget<TabBar>(find.byType(TabBar));
      expect(bar.isScrollable, isTrue);
      expect(bar.tabAlignment, TabAlignment.start);
      expect(bar.indicatorSize, TabBarIndicatorSize.label);
      expect(bar.indicatorWeight, 3);
      await tester.tap(find.text('Popular'));
      await tester.pumpAndSettle();
      expect(selected, 1);
      expect(find.text('Popular books'), findsOneWidget);
    },
  );
}
