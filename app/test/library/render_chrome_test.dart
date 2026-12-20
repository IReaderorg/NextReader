import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/settings.dart';

import '../../performance_test/chrome.dart';
import '../../performance_test/fixtures.dart';
import '../l10n/feature_locale.dart';

void main() {
  testWidgets('probe controls overlay the moving content and leave on Back', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = ScrollController(keepScrollOffset: false);
    final settings = ReadingPreferences(null);
    addTearDown(controller.dispose);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          extendBody: true,
          body: const SizedBox.expand(),
          bottomNavigationBar: renderNavigation(),
        ),
        language: 'ar',
        scale: 1.4,
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byType(ReaderNavigation);
    expect(tester.widget<ReaderNavigation>(bar).selected, ReaderTab.library);
    final route = MaterialPageRoute<void>(
      builder: (_) => ReadingScope(
        preferences: settings,
        child: RenderReader(
          title: 'Book',
          scroll: controller,
          chapter: ReaderChapter(
            title: 'Dawn',
            index: 1,
            count: 3,
            active: true,
            settings: settings,
            onAction: (_) => fail('no reader interactions in the probe'),
            child: ChapterBody(text: prose(120)),
          ),
        ),
      ),
    );
    unawaited(Navigator.of(tester.element(bar)).push(route));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(route.animation!.status, AnimationStatus.forward);
    expect(find.byType(ReaderTopBar), findsOneWidget);
    final footer = find.byType(ReaderNavigationBar);
    expect(tester.widget<ReaderNavigationBar>(footer).index, 1);
    await tester.pumpAndSettle();
    final body = find.byType(SingleChildScrollView);
    final viewport = tester.getRect(body);
    expect(viewport.overlaps(tester.getRect(footer)), isTrue);
    expect(
      viewport.overlaps(tester.getRect(find.byType(ReaderTopBar))),
      isTrue,
    );
    controller.jumpTo(controller.position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    final progress = find.byKey(const Key('reader-progress'));
    expect(tester.widget<Slider>(progress).value, closeTo(.5, .001));
    expect(find.byType(ChapterBody), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(footer, findsNothing);
    expect(find.byType(ReaderTopBar), findsNothing);
    expect(controller.hasClients, isFalse);
    expect(bar, findsOneWidget);
  });
}
