import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'storage reports the number of cached images and memory independently',
    () async {
      final en = await AppStrings.load(const Locale('en'));
      final es = await AppStrings.load(const Locale('es'));
      expect(
        en.storageHubImageCacheDetail(0, 0),
        '0 cached images · 0 KB in memory',
      );
      expect(
        en.storageHubImageCacheDetail(1, 256),
        '1 cached image · 256 KB in memory',
      );
      expect(
        es.storageHubImageCacheDetail(1, 12),
        '1 imagen en caché · 12 KB en memoria',
      );
      expect(
        es.storageHubImageCacheDetail(3, 1),
        '3 imágenes en caché · 1 KB en memoria',
      );
    },
  );

  for (final locale in ['en', 'ar']) {
    testWidgets(
      'compact $locale settings give labels room and separate commands from navigation',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        var cleared = 0;
        var opened = 0;
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            theme: ThemeData(
              brightness: Brightness.dark,
              visualDensity: VisualDensity.compact,
            ),
            home: Builder(
              builder: (context) {
                final s = context.l10n;
                return MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(1.5)),
                  child: Scaffold(
                    body: ListView(
                      children: [
                        SectionHeader(s.storageHubMaintenance, count: 2),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.photo_library_outlined,
                              title: s.storageHubClearImageCache,
                              showChevron: false,
                              onTap: () => cleared++,
                            ),
                            ActionTile(
                              icon: Icons.monitor_heart_outlined,
                              title: s.diagnosticsTitle,
                              onTap: () => opened++,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final header = find.byType(SectionHeader);
        final s = tester.element(header).l10n;
        final badge = tester.getRect(find.byType(CountBadge));
        final label = tester.getRect(find.text(s.storageHubMaintenance));
        expect(label.width, greaterThan(200));
        expect(label.overlaps(badge), isFalse);
        expect(badge.center.dx < label.center.dx, locale == 'ar');
        expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
        for (final target in [
          s.storageHubClearImageCache,
          s.diagnosticsTitle,
        ]) {
          final tile = find.widgetWithText(ListTile, target);
          expect(tester.getSize(tile).height, greaterThanOrEqualTo(48));
          await tester.tap(tile);
        }
        expect([cleared, opened], [1, 1]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
