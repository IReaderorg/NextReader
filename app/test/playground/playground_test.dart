import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/features/downloads/presentation/storage_cleanup_page.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/sources/presentation/installed_source_tile.dart';
import 'package:nextreader/features/speech/presentation/playback_bar.dart';
import 'package:nextreader/features/translation/presentation/editors.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../../playground/catalog.dart';
import '../../playground/preview.dart';
import '../../playground/workbench.dart';

void main() {
  testWidgets('phone preview shows the shortcut on a second activation', (
    tester,
  ) async {
    await preview(
      tester,
      const Preview(
        story: Story.navigation,
        locale: 'es',
        scale: 1.75,
        size: Size(320, 680),
      ),
    );
    final labels = tester.element(find.byType(ReaderNavigation)).l10n;
    final updates = find.byKey(const ValueKey(ReaderTab.updates));
    await tester.tap(updates);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text(labels.updates), findsOneWidget);
    await tester.tap(updates);
    await tester.pumpAndSettle();
    expect(find.text(labels.downloads), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(ReaderTab.more)));
    await tester.pumpAndSettle();
    expect(find.text(labels.downloads), findsNothing);
    expect(find.text(labels.more), findsOneWidget);
  });

  testWidgets('rail preserves all five touch targets at large scale', (
    tester,
  ) async {
    for (final scale in [1.0, 1.8]) {
      await preview(
        tester,
        Preview(
          story: Story.navigation,
          size: const Size(1024, 760),
          scale: scale,
        ),
      );
      final destinations = find.descendant(
        of: find.byType(ReaderNavigation),
        matching: find.byType(InkWell),
      );
      expect(destinations, findsNWidgets(ReaderTab.values.length));
      final sizes = destinations.evaluate().map((e) => e.size!.width).toSet();
      expect(sizes, hasLength(1));
      expect(sizes.single, greaterThanOrEqualTo(56));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.tap(destinations.last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ReaderNavigation>(find.byType(ReaderNavigation)).selected,
        ReaderTab.more,
      );
    }
  });

  testWidgets('Arabic chapter rows show offline state and transfer actions', (
    tester,
  ) async {
    await preview(tester, const Preview(story: Story.chapterRow, locale: 'ar'));
    Finder inRow(int index, Finder target) => find.descendant(
      of: find.byWidgetPredicate((w) => w is ChapterRow && w.index == index),
      matching: target,
    );
    final s = tester.element(find.byType(ChapterRow).first).l10n;
    expect(find.text('Online'), findsNothing);
    expect(find.text('عبر الإنترنت'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(RegExp.escape(s.online))),
      findsNothing,
    );
    expect(inRow(1, find.text('دون اتصال')), findsOneWidget);
    expect(inRow(1, find.byIcon(Icons.done_rounded)), findsOneWidget);
    expect(inRow(1, find.byIcon(Icons.bookmark_rounded)), findsOneWidget);
    expect(inRow(2, find.byIcon(Icons.menu_book_rounded)), findsOneWidget);

    final download = inRow(3, find.byTooltip(s.download));
    final remove = inRow(3, find.byTooltip(s.deleteContent));
    final offline = inRow(3, find.text(s.offline));
    expect(offline, findsNothing);
    await tester.tap(download.hitTestable());
    await tester.pumpAndSettle();
    expect(offline, findsOneWidget);
    expect(download, findsNothing);
    await tester.tap(remove.hitTestable());
    await tester.pumpAndSettle();
    expect(offline, findsNothing);
    expect(remove, findsNothing);
    expect(download.hitTestable(), findsOneWidget);
    expect(find.text(s.online), findsNothing);
  });

  testWidgets('loading remains identifiable without motion on E-Ink', (
    tester,
  ) async {
    await preview(
      tester,
      const Preview(
        story: Story.states,
        scene: Scene.loading,
        appearance: Appearance.ink,
      ),
    );
    final s = tester.element(find.byKey(const Key('preview-surface'))).l10n;
    expect(find.bySemanticsLabel(s.loading), findsOneWidget);
    expect(find.byIcon(Icons.hourglass_empty), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  test(
    'direct selections round trip and invalid dimensions fall back safely',
    () {
      final chosen = Preview.fromUri(
        Uri.parse(
          '?story=book-details&lang=fa&theme=ink&dir=ltr&scale=1.6&width=320&height=720&long=true&state=partial',
        ),
      );
      expect(chosen.story, Story.bookDetails);
      expect(chosen.locale, 'fa');
      expect(chosen.appearance, Appearance.ink);
      expect(chosen.direction, TextDirection.ltr);
      expect(chosen.scale, 1.6);
      expect(chosen.size, const Size(320, 720));
      expect(chosen.longText, isTrue);
      expect(chosen.scene, Scene.partial);
      expect(Preview.fromUri(chosen.uri).uri, chosen.uri);
      final invalid = Preview.fromUri(
        Uri.parse('?story=nope&width=NaN&height=Infinity&scale=-6&lang=bad'),
      );
      expect(invalid.story, Story.library);
      expect(invalid.size.width.isFinite, isTrue);
      expect(invalid.size.height.isFinite, isTrue);
      expect(invalid.locale, 'en');
      expect(invalid.scale, inInclusiveRange(1, 2));
      for (final story in Story.values) {
        expect(Preview.fromUri(Preview(story: story).uri).story, story);
      }
      expect(
        Preview.launch(Uri.parse('?story=reader'), '').story,
        Story.reader,
      );
      expect(
        Preview.launch(Uri.parse('?story=reader'), 'book-details').story,
        Story.bookDetails,
      );
      final other = Preview.launch(
        Uri(),
        'story=downloads&lang=ar&state=offline',
      );
      expect(other.story, Story.downloads);
      expect(other.locale, 'ar');
      expect(other.scene, Scene.offline);
      expect(
        Preview.launch(Uri.parse('?content=secret'), '').uri.toString(),
        isNot(contains('secret')),
      );
    },
  );

  test('production and preview composition stay independent', () {
    for (final path in ['lib/main.dart', 'lib/app.dart']) {
      expect(File(path).readAsStringSync(), isNot(contains('playground/')));
    }
    for (final file in Directory(
      'playground',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final imports = file.readAsLinesSync().where(
        (line) => line.startsWith('import '),
      );
      for (final dependency in imports) {
        expect(
          dependency,
          isNot(
            matches(
              r'bridge/|dart:io|dart:html|package:http/|shared_preferences|app_services|package:nextreader/(app|main)\.dart|\.\./test/',
            ),
          ),
          reason: file.path,
        );
      }
    }
  });

  for (final story in Story.values) {
    testWidgets('narrow scaled RTL ${story.name} uses the production theme', (
      tester,
    ) async {
      await preview(
        tester,
        Preview(
          story: story,
          locale: 'fa',
          appearance: Appearance.ink,
          scale: 1.75,
          longText: true,
          size: const Size(320, 680),
        ),
      );
      final context = tester.element(find.byKey(const Key('preview-surface')));
      expect(context.l10n.locale.languageCode, 'fa');
      expect(Directionality.of(context), TextDirection.rtl);
      expect(MediaQuery.disableAnimationsOf(context), isTrue);
      expect(MediaQuery.textScalerOf(context).scale(16), 28);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'all states are interactive and retry restores the success example',
    (tester) async {
      for (final scene in Scene.values) {
        await preview(
          tester,
          Preview(story: Story.states, scene: scene, locale: 'es'),
        );
        expect(find.byKey(Key('state-${scene.name}')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await preview(
        tester,
        const Preview(story: Story.states, scene: Scene.error, locale: 'es'),
      );
      final context = tester.element(find.byKey(const Key('preview-surface')));
      await tester.tap(find.text(context.l10n.retry));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('state-success')), findsOneWidget);
    },
  );

  testWidgets(
    'representative previews mount the shared widgets and release them',
    (tester) async {
      for (final example in <Story, Type>{
        Story.library: BookTile,
        Story.reader: ChapterBody,
        Story.bookDetails: ChapterRow,
        Story.downloads: DownloadsPage,
        Story.speech: PlaybackBar,
        Story.sources: InstalledSourceTile,
        Story.navigation: ReaderNavigation,
        Story.emptyPanel: EmptyPanel,
      }.entries) {
        await preview(tester, Preview(story: example.key));
        expect(
          find.byType(example.value),
          findsWidgets,
          reason: example.key.name,
        );
      }
      await preview(tester, const Preview(story: Story.translation));
      await tester.tap(find.byKey(const Key('sample-edit-rule')));
      await tester.pumpAndSettle();
      expect(find.byType(RuleEditor), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'buttons have names, usable touch targets and keyboard activation',
    (tester) async {
      await preview(tester, const Preview(story: Story.buttons, locale: 'es'));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sample-activated')), findsOneWidget);
    },
  );

  testWidgets('a retry loads the fixture queue and pause is local', (
    tester,
  ) async {
    await preview(
      tester,
      const Preview(story: Story.downloads, scene: Scene.error, locale: 'es'),
    );
    final s = tester.element(find.byKey(const Key('preview-surface'))).l10n;
    Future<void> openActions() async {
      await tester.tap(find.byTooltip(s.downloadActions));
      await tester.pumpAndSettle();
    }

    expect(find.text(s.downloadLoadFailed), findsOneWidget);
    await tester.tap(find.text(s.refresh));
    await tester.pumpAndSettle();
    expect(find.text(s.playgroundSampleTitle), findsWidgets);
    await openActions();
    await tester.tap(find.text(s.bookFlowPauseQueue(1)));
    await tester.pumpAndSettle();
    await openActions();
    expect(find.text(s.bookFlowResumeQueue(1)), findsOneWidget);
    expect(find.text(s.bookFlowPauseQueue(1)), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await preview(tester, const Preview(story: Story.reader));
    await preview(tester, const Preview(story: Story.downloads, locale: 'es'));
    await openActions();
    expect(find.text(s.bookFlowPauseQueue(1)), findsOneWidget);
    expect(find.text(s.bookFlowResumeQueue(1)), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'nested cleanup stays on the unlinked fixture even after navigation',
    (tester) async {
      await preview(
        tester,
        const Preview(story: Story.downloads, scene: Scene.partial),
      );
      final context = tester.element(find.byType(DownloadsPage));
      final service = DownloadScope.of(context);
      final strings = context.l10n;
      expect(service.library, isA<PreviewLibrary>());
      expect(service.registry.entries, isEmpty);
      await tester.tap(find.byTooltip(strings.downloadActions));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.downloadStorageCleanup));
      await tester.pumpAndSettle();
      final cleanup = tester.element(find.byType(StorageCleanupPage));
      expect(DownloadScope.of(cleanup), same(service));
      expect(await service.library.linkedIds(), isEmpty);
      expect(find.text(strings.storageHubOfflineRatio(8, 24)), findsOneWidget);
      expect(find.text(strings.storageHubProtected(8)), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text(strings.playgroundSampleTitle),
        200,
        scrollable: find
            .descendant(
              of: find.byType(StorageCleanupPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.playgroundSampleTitle), findsWidgets);
      Navigator.pop(cleanup);
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the community example never proposes real account configuration',
    (tester) async {
      await preview(tester, const Preview(story: Story.community));
      final s = tester.element(find.byKey(const Key('preview-surface'))).l10n;
      expect(find.text(s.communityConfigure), findsNothing);
      await tester.tap(find.text(s.retry));
      await tester.pumpAndSettle();
      expect(find.text(s.playgroundSynthetic), findsOneWidget);
    },
  );

  testWidgets(
    'the source tile previews pin and activation without installing',
    (tester) async {
      await preview(tester, const Preview(story: Story.sources, locale: 'ar'));
      final s = tester.element(find.byKey(const Key('preview-surface'))).l10n;
      expect(
        Directionality.of(tester.element(find.byType(Switch))),
        TextDirection.rtl,
      );
      await tester.tap(find.byTooltip(s.sourceHubPin));
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.sourceHubUnpin), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.byType(InstalledSourceTile), findsOneWidget);
      expect(find.byTooltip(s.sourceHubUnpin), findsNothing);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.sourceHubUnpin), findsOneWidget);
    },
  );

  testWidgets(
    'reset clears local changes even when the viewport already has defaults',
    (tester) async {
      await sizeView(tester, const Size(1050, 840));
      await tester.pumpWidget(
        const Playground(initial: Preview(story: Story.switches)),
      );
      await tester.pumpAndSettle();
      final tile = find.byType(SwitchListTile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      final s = tester.element(tile).l10n;
      await tester.tap(find.byTooltip(s.reset));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    },
  );

  testWidgets('overridden reading direction reaches the production dialog', (
    tester,
  ) async {
    await preview(
      tester,
      const Preview(
        story: Story.dialog,
        locale: 'es',
        direction: TextDirection.rtl,
      ),
    );
    await tester.tap(find.byKey(const Key('sample-open')));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(AlertDialog));
    expect(Directionality.of(context), TextDirection.rtl);
    expect(context.l10n.locale.languageCode, 'es');
    final strings = context.l10n;
    await tester.tap(find.text(strings.downloadClearAll));
    await tester.pumpAndSettle();
    expect(find.text(strings.downloadCleared), findsOneWidget);
  });

  testWidgets(
    'catalog search opens a story and controls remain inside the workbench',
    (tester) async {
      await sizeView(tester, const Size(360, 720));
      await tester.pumpWidget(const Playground(initial: Preview()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('playground-catalog')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('catalog-filter')), 'reader');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('choose-reader')));
      await tester.pumpAndSettle();
      expect(find.byType(ChapterBody), findsOneWidget);
      await tester.tap(find.byKey(const Key('playground-controls')));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('preview-long-text'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    },
  );
}

Future<void> sizeView(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> preview(WidgetTester tester, Preview sample) async {
  await sizeView(tester, sample.size);
  await tester.pumpWidget(
    StoryView(key: ValueKey(sample.uri.toString()), sample: sample),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}
