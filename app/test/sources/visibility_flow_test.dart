import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'install_script_test.dart' show Cache;
import 'orders_test.dart' show OrderedShelf;
import 'registry.dart' show MemoryStore;
import 'visibility_case.dart' show flagged, repository;

void main() {
  testWidgets(
    'the privacy control filters repository results without fetching hidden extensions',
    (tester) async {
      final registry = SourceRegistry(MemoryStore());
      await registry.load();
      final cache = Cache();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        OrderedShelf(),
        QueuePreferences(null),
      );
      addTearDown(service.dispose);
      final installer = InstallScript(
        registry,
        cache,
        digest: scriptDigest,
        available: () async => true,
      );
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      onPressed: () =>
                          showPrivacyPreferences(context, settings),
                      child: const Text('Privacy'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AddSourcePage(
                            repository: repository,
                            initialPreview: (
                              origin: repository,
                              batch: (
                                sources: [],
                                extensions: [flagged],
                                rejected: 0,
                              ),
                            ),
                            scriptInstaller: installer,
                          ),
                        ),
                      ),
                      child: const Text('Index'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> select(String label) async {
        final text = find.text(label);
        await tester.ensureVisible(text);
        await tester.tap(text);
        await tester.pumpAndSettle();
      }

      await select('Index');
      expect(find.text(flagged.name), findsNothing);
      expect(find.textContaining('18+'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await select('Privacy');
      await select('Show NSFW Content');
      expect(registry.showAdult, isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await select('Index');
      expect(find.text(flagged.name), findsOneWidget);
      expect(find.textContaining('18+'), findsOneWidget);
      expect(cache.requests, 0);
    },
  );
}
