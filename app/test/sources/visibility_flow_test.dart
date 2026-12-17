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

import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'visibility_case.dart' show flagged, repository, marked;

class _Online extends OrderedShelf {
  @override
  Future<BookDetails> details(Source source, RemoteBook book) async => (
    book: book,
    summary: 'Details',
    chapters: [(title: 'Chapter one', url: source.base.resolve('ch1'))],
  );
  @override
  Future<String> read(Source source, RemoteChapter chapter) async =>
      'Chapter contents';
}

void main() {
  testWidgets(
    'a live chapter and the book beneath it are hidden when access ends',
    (tester) async {
      final registry = SourceRegistry(MemoryStore());
      await registry.setShowAdult(true);
      await registry.install([marked], repository);
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        _Online(),
        QueuePreferences(null),
      );
      addTearDown(service.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: MaterialApp(
            home: DetailsPage(
              match: (
                source: marked,
                book: (
                  title: 'Marked title',
                  author: 'Author',
                  url: marked.base.resolve('one'),
                ),
              ),
              onSave: (_, _, _) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Marked title'), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chapter one'));
      await tester.pumpAndSettle();
      expect(find.text('Chapter one'), findsOneWidget);
      expect(find.byTooltip('Next chapter'), findsOneWidget);
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      expect(find.text('Chapter one'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Marked title'), findsNothing);
      expect(find.text('Adult Content Lock'), findsOneWidget);
    },
  );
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
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      expect(find.text(flagged.name), findsNothing);
      expect(find.textContaining('18+'), findsOneWidget);
      registry.restrictAdult(false);
      await tester.pumpAndSettle();
      expect(find.text(flagged.name), findsOneWidget);
      await select(flagged.name);
      await select('Review extension');
      expect(find.text(flagged.name), findsOneWidget);
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      expect(find.text(flagged.name), findsNothing);
      expect(cache.requests, 0);
    },
  );
}
