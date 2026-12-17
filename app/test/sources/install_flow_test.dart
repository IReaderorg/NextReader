import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';

import 'install_script_test.dart' show Cache;
import 'registry.dart' show MemoryStore;
import 'script_registry_test.dart' show listingJson;

void main() {
  testWidgets(
    'opening an index does not download modules or grant sites, then a reviewed module can be installed',
    (tester) async {
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final files = Cache();
      final registry = SourceRegistry(MemoryStore());
      final installer = InstallScript(
        registry,
        files,
        digest: scriptDigest,
        available: () async => true,
      );
      final repo = Uri.parse('https://repo.example.org/plugins.json');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.push<bool>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => AddSourcePage(
                      repository: repo,
                      initialPreview: (
                        origin: repo,
                        batch: decodeSources(listingJson),
                      ),
                      scriptInstaller: installer,
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final button = find.text(label).last;
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await tap('Open');
      await tap('Books');
      expect(files.requests, 0);
      await tap('Review extension');
      expect(files.requests, 0);
      await tap('Download for review');
      expect(files.requests, 1);
      expect(registry.entries, isEmpty);
      expect(find.textContaining('injected.example.org'), findsNothing);
      expect(
        find.byKey(const Key('approved-sites')),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(' / '),
      );
      await tester.drag(find.byType(ListView).last, const Offset(0, -480));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton).last).onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const Key('approved-sites')),
        'https://read.example.org',
      );
      await tester.pumpAndSettle();
      await tap('I trust this publisher and approve these sites');
      await tap('Install');
      expect(files.saves, 1);
      expect(registry.entries.single.source.script!.origins, [
        'https://read.example.org',
      ]);
      expect(find.text('Open'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
