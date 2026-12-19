import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/presentation/community_hub_page.dart';
import 'package:nextreader/features/community/presentation/feature_store_page.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/more/presentation/more_page.dart';
import 'package:nextreader/features/preferences/settings_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'community_fixture.dart';

void main() {
  testWidgets('More opens the localized hub with the scoped service', (
    tester,
  ) async {
    final community = CommunityFixture();
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final s = await mountCommunity(
      tester,
      community,
      Scaffold(
        body: MorePage(
          library: PreviewLibrary(empty: true),
          settings: settings,
          onChanged: () {},
        ),
      ),
    );
    expect(find.text('Centro de la comunidad'), findsOneWidget);
    expect(find.text(s.communityHubBrowse), findsOneWidget);
    await pressCommunity(tester, find.text(s.communityHub));
    final page = tester.widget<CommunityHubPage>(find.byType(CommunityHubPage));
    expect(page.repository, same(community));
    expect(find.text(s.communityBackendMissing), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'localized Settings search finds the hub and store by keywords and opens scoped routes',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final library = PreviewLibrary(empty: true);
      final downloads = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(downloads.dispose);
      final community = CommunityFixture()..plugins = [plugin];
      final s = await mountCommunity(
        tester,
        community,
        DownloadScope(
          downloads: downloads,
          child: SettingsPage(
            library: library,
            settings: settings,
            onChanged: () {},
          ),
        ),
      );
      await pressCommunity(tester, find.byTooltip('Buscar ajustes'));
      expect(find.text(s.searchSettingsHint), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'donaciones');
      await tester.pumpAndSettle();
      expect(find.text(s.communityHubSettings), findsOneWidget);
      expect(find.text(s.featureStore), findsNothing);
      await pressCommunity(tester, find.text(s.communityHub));
      expect(
        tester
            .widget<CommunityHubPage>(find.byType(CommunityHubPage))
            .repository,
        same(community),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'piedras');
      await tester.pumpAndSettle();
      expect(find.text(s.communityStoreBrowse), findsOneWidget);
      await pressCommunity(tester, find.text(s.featureStore));
      expect(
        tester
            .widget<FeatureStorePage>(find.byType(FeatureStorePage))
            .repository,
        same(community),
      );
      expect(find.text(plugin.name), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'x-empty-query-x');
      await tester.pumpAndSettle();
      expect(find.text(s.noMatchingSettings), findsOneWidget);
      expect(find.text(s.settingsNoMatchHint), findsOneWidget);
      await pressCommunity(tester, find.text(s.clearSearch));
      await pressCommunity(tester, find.byTooltip(s.closeSearch));
      expect(find.byTooltip(s.searchSettings), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
