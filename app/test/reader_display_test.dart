import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'the reader releases the display request while inactive, covered or closed',
    (tester) async {
      final requests = <bool>[];
      const channel = MethodChannel('dev.nextreader.app/display');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (method) async {
        expect(method.method, 'keepScreenOn');
        requests.add(method.arguments as bool);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({'keepScreenOn': true});
      final prefs = await SharedPreferences.getInstance();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        NextReader(library: PreviewLibrary(), preferences: prefs),
      );
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Reader actions'), findsOneWidget);
      expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
      expect(requests, [true]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(requests.last, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(requests.last, isTrue);
      await tester.tap(find.byTooltip('Reader actions'));
      await tester.pumpAndSettle();
      expect(requests.last, isFalse);
      await tester.tap(find.text('Notes'));
      await tester.pumpAndSettle();
      expect(requests.last, isFalse);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(requests.last, isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(requests.last, isFalse);
    },
  );
}
