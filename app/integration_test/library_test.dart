import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nextreader/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native engine opens a full sample on device', (tester) async {
    app.main();
    await tester.pumpAndSettle();
    await tester.tap(find.text('The Night Ferry').first);
    await tester.pumpAndSettle();
    // The final paragraph exists only in the native sample.
    expect(find.textContaining('Your father said'), findsOneWidget);
  });
}
