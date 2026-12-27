import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey, Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/features/reader/domain/reader_backdrop.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVault, TestVerifier;
import 'backdrop_fixture.dart';

Future<ReadingPreferences> _options(
  WidgetTester tester,
  BackdropFixture store, {
  SecurityController? security,
  bool arabic = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final settings = ReadingPreferences(null, backdrop: store);
  addTearDown(settings.dispose);
  final content = localizedFeature(
    Scaffold(
      body: SingleChildScrollView(
        child: ListenableBuilder(
          listenable: settings,
          builder: (_, _) => ReaderNavigationControls(settings: settings),
        ),
      ),
    ),
    language: arabic ? 'ar' : 'es',
    scale: arabic ? 2 : 1,
  );
  await tester.pumpWidget(
    security == null
        ? content
        : SecurityScope(controller: security, child: content),
  );
  await tester.pumpAndSettle();
  return settings;
}

Future<void> _read(
  WidgetTester tester,
  ReadingPreferences settings, {
  SecurityController? security,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final library = PreviewLibrary(empty: true);
  final book = await library.saveBook('Local', 'Fixture', [
    (title: 'First', text: 'Morning light.\n' * 45),
    (title: 'Second', text: 'Evening light.\n' * 45),
  ]);
  final reader = ReadingScope(
    preferences: settings,
    child: localizedFeature(
      ReaderPage(
        book: book,
        library: library,
        chapters: await library.contents(book.id),
        start: 0,
        settings: settings,
      ),
    ),
  );
  await tester.pumpWidget(
    security == null
        ? reader
        : SecurityScope(controller: security, child: reader),
  );
  await tester.pumpAndSettle();
}

Finder _colorsScroll() => find
    .descendant(
      of: find.byKey(const PageStorageKey(('reader-settings', 2))),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _tap(WidgetTester tester, String key) async {
  final target = paperControl(key);
  if (key == 'choice' && target.evaluate().isEmpty) {
    tester.state<ScrollableState>(_colorsScroll()).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(target, 100, scrollable: _colorsScroll());
  }
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

Future<SecurityController> _gate() async {
  final gate = SecurityController(
    AppLock(TestVault(), TestVerifier()),
    protect: (_) async => true,
    authenticate: (_) async => true,
    supportsDevice: () async => false,
  );
  addTearDown(gate.dispose);
  await gate.load();
  await gate.session.setSecret(SecretKind.pin, '4567');
  return gate;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List first, second;
  setUpAll(() async {
    first = await paperSample();
    second = await paperSample(inverse: true);
  });

  testWidgets(
    'Colors previews the selected copy and only applies it after approval',
    (tester) async {
      final store = BackdropFixture()..picked = first;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      final beforePicking = settings.readerOptions.encode();
      await _read(tester, settings);
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      await tapVisible(tester, find.text(labels.settings));
      expect(paperControl('choice'), findsNothing);
      await tapVisible(tester, find.text(labels.readerColors));
      expect(find.text('Imagen de fondo'), findsOneWidget);
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      expect(store.writes, isEmpty);
      await _tap(tester, 'cancel');
      expect(store.current, isNull);
      expect(paperControl('preview'), findsNothing);
      store.picked = second;
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      await _tap(tester, 'apply');
      expect(store.writes, [(null, second)]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await waitForPaper(tester, 'image');
      expect(store.reads, ['chosen-1']);
      expect(settings.readerOptions.encode(), beforePicking);
      expect(ReadingPreferences.preview(settings).backdrop, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'returning before an approved replacement finishes waits for the current copy',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'old'
        ..bytes = first
        ..picked = second;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await _read(tester, settings);
      await waitForPaper(tester, 'image');
      final original = tester.widget<RawImage>(paperControl('image')).image!;
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      await tapVisible(tester, find.text(labels.settings));
      expect(original.debugDisposed, isTrue);
      await tapVisible(tester, find.text(labels.readerColors));
      await tapVisible(tester, find.byKey(const Key('reader-paper-0')));
      tester.state<ScrollableState>(_colorsScroll()).position.jumpTo(0);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const Key('reader-paper-reset')));
      expect(store.removes, isEmpty);
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      final publish = Completer<void>();
      store.waitForWrite = publish.future;
      await _tap(tester, 'apply');
      expect(store.current, 'old');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(paperControl('image'), findsNothing);
      expect(store.reads, ['old']);
      publish.complete();
      await waitForPaper(tester, 'image');
      expect(store.reads, ['old', 'chosen-1']);
      expect(store.writes, [('old', second)]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an unavailable destination never opens storage or the picker', (
    tester,
  ) async {
    final store = BackdropFixture()..access = BackdropAccess.unavailable;
    await _options(tester, store);
    expect(find.textContaining('servidor local'), findsOneWidget);
    expect(tester.widget<ListTile>(paperControl('choice')).enabled, isFalse);
    expect((store.checks, store.picks), (0, 0));
  });

  testWidgets(
    'Arabic server disclosure comes before picking at 320 dp and double scale',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = BackdropFixture()
        ..access = BackdropAccess.localServer
        ..picked = first;
      await _options(tester, store, arabic: true);
      expect(find.text('صورة الخلفية'), findsOneWidget);
      expect(
        tester.getSize(paperControl('choice')).height,
        greaterThanOrEqualTo(Space.target),
      );
      await _tap(tester, 'choice');
      expect(find.textContaining('الخادم المحلي'), findsOneWidget);
      expect(find.text('اختيار صورة'), findsOneWidget);
      expect(store.picks, 0);
      await _tap(tester, 'cancel');
      expect(store.picks, 0);
      await _tap(tester, 'choice');
      await _tap(tester, 'approve');
      await waitForPaper(tester, 'preview');
      expect(store.prepares, 1);
      await _tap(tester, 'cancel');
      expect(store.writes, isEmpty);
      store.pickError = BackdropIssue.tooLarge;
      await _tap(tester, 'choice');
      await _tap(tester, 'approve');
      expect(find.textContaining('ميبيبايت'), findsOneWidget);
      expect(paperControl('retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late reads after a cover cannot reveal an image or replace a new session',
    (tester) async {
      final gate = await _gate();
      gate.lockNow();
      final delayed = Completer<Uint8List>();
      final store = BackdropFixture()
        ..current = 'first'
        ..waitForRead = delayed.future;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await _read(tester, settings, security: gate);
      expect(store.checks, 0);
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      // Opening a chapter while sealed is cancelled. Unlocking must not
      // replay the open or read the backdrop before the reader retries.
      expect(gate.sealed, isFalse);
      expect(find.byType(ChapterBody), findsNothing);
      expect(store.checks, 0);
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      await tapVisible(tester, find.widgetWithText(FilledButton, labels.retry));
      expect(find.byType(ChapterBody), findsOneWidget);
      expect(store.reads, ['first']);
      gate.lockNow();
      await tester.pumpAndSettle();
      expect(paperControl('image'), findsNothing);
      expect(store.reads, ['first']);
      store
        ..current = 'second'
        ..bytes = second
        ..waitForRead = null;
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      await waitForPaper(tester, 'image');
      final image = tester.widget<RawImage>(paperControl('image')).image;
      delayed.complete(first);
      await tester.pumpAndSettle();
      expect(tester.widget<RawImage>(paperControl('image')).image, same(image));
      gate.lockNow();
      await tester.pumpAndSettle();
      expect(paperControl('image'), findsNothing);
      expect(image!.debugDisposed, isTrue);
      expect(store.reads, ['first', 'second']);
    },
  );

  testWidgets(
    'picker return waits for foreground and fresh approval after unlocking',
    (tester) async {
      final gate = await _gate();
      final picker = Completer<void>();
      final store = BackdropFixture()
        ..picked = first
        ..waitForPicker = picker.future;
      await _options(tester, store, security: gate);
      await _tap(tester, 'choice');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      gate.background();
      picker.complete();
      await tester.pump();
      expect(store.prepares, 0);
      gate.resume();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.prepares, 0);
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      expect(store.prepares, 0);
      await _tap(tester, 'approve');
      await waitForPaper(tester, 'preview');
      expect(store.prepares, 1);
      gate.lockNow();
      await tester.pumpAndSettle();
      expect(paperControl('preview'), findsNothing);
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      expect(paperControl('apply'), findsNothing);
      expect(store.writes, isEmpty);
    },
  );

  testWidgets(
    'leaving the picker route forbids stale preparation or replacement',
    (tester) async {
      final pending = Completer<void>();
      final store = BackdropFixture()
        ..picked = first
        ..waitForPicker = pending.future;
      await _options(tester, store);
      await _tap(tester, 'choice');
      final nav = Navigator.of(tester.element(paperControl('choice')));
      final done = nav.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold()),
      );
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      await done;
      pending.complete();
      await tester.pumpAndSettle();
      expect(store.prepares, 0);
      expect(store.writes, isEmpty);
      expect(paperControl('apply'), findsNothing);
    },
  );

  testWidgets(
    'replacement and removal compare the approved revision and never replay on conflict',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'old'
        ..bytes = first
        ..picked = second;
      final settings = await _options(tester, store);
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      store.current = 'other';
      await _tap(tester, 'apply');
      expect(store.writes, [('old', second)]);
      expect(store.bytes, same(first));
      expect(find.textContaining('cambió'), findsOneWidget);
      expect(paperControl('apply'), findsNothing);
      await _tap(tester, 'retry');
      expect(store.writes, hasLength(1));
      await _tap(tester, 'remove');
      await waitForPaper(tester, 'current');
      expect(store.removes, isEmpty);
      await _tap(tester, 'cancel');
      await _tap(tester, 'remove');
      await waitForPaper(tester, 'current');
      store.current = 'newer';
      await _tap(tester, 'confirm-remove');
      expect(store.removes, ['other']);
      expect(store.current, 'newer');
      await _tap(tester, 'retry');
      await settings.update(palette: Palette.ink);
      await tester.pumpAndSettle();
      await _tap(tester, 'remove');
      expect(paperControl('current'), findsNothing);
      await _tap(tester, 'confirm-remove');
      expect(store.removes, ['other', 'newer']);
      expect(store.current, isNull);
      expect(paperControl('remove'), findsNothing);
    },
  );

  testWidgets(
    'full preferences accepts keyboard input and Back discards an unapproved preview',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(1120, 830));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = BackdropFixture()..picked = first;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await tester.pumpWidget(localizedFeature(const Scaffold()));
      await tester.pumpAndSettle();
      expect(store.checks, 0);
      final done = showReaderPreferences(
        tester.element(find.byType(Scaffold)),
        settings,
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        paperControl('choice'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.text('Imagen de fondo'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await waitForPaper(tester, 'preview');
      final photo = tester.widget<RawImage>(paperControl('preview')).image!;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await done;
      expect(photo.debugDisposed, isTrue);
      expect(store.writes, isEmpty);
      expect(store.removes, isEmpty);
    },
  );

  testWidgets(
    'a missing response blocks removal, a damaged owned copy stays removable',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'owned'
        ..readError = BackdropIssue.failed;
      await _options(tester, store);
      await _tap(tester, 'remove');
      expect(paperControl('confirm-remove'), findsNothing);
      expect(store.removes, isEmpty);
      store.readError = BackdropIssue.invalidImage;
      await _tap(tester, 'retry');
      await _tap(tester, 'remove');
      expect(find.textContaining('No se puede mostrar'), findsOneWidget);
      expect(paperControl('current'), findsNothing);
      expect(store.removes, isEmpty);
      await _tap(tester, 'confirm-remove');
      expect(store.removes, ['owned']);
    },
  );

  testWidgets(
    'failed reads retry without deletion, invalid or cancelled selection keeps the copy',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'old'
        ..bytes = first
        ..revisionError = StateError('private');
      await _options(tester, store);
      expect(paperControl('retry'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(store.removes, isEmpty);
      store.revisionError = null;
      await _tap(tester, 'retry');
      await _tap(tester, 'choice');
      expect(paperControl('remove'), findsOneWidget);
      store.picked = Uint8List.fromList([0, 1, 2]);
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'retry');
      expect(paperControl('apply'), findsNothing);
      expect(store.writes, isEmpty);
      expect(store.current, 'old');
    },
  );

  testWidgets('a repeated row action cannot approve a server disclosure', (
    tester,
  ) async {
    final store = BackdropFixture()
      ..access = BackdropAccess.localServer
      ..picked = first;
    await _options(tester, store);
    final action = tester.widget<ListTile>(paperControl('choice')).onTap!;
    action();
    action();
    await tester.pump();
    expect(store.picks, 0);
    expect(paperControl('approve'), findsOneWidget);
  });

  testWidgets(
    'navigation during picker background invalidates the original request',
    (tester) async {
      final picker = Completer<void>();
      final store = BackdropFixture()
        ..picked = first
        ..waitForPicker = picker.future;
      await _options(tester, store);
      final nav = Navigator.of(tester.element(paperControl('choice')));
      await _tap(tester, 'choice');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      final pushed = nav.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold()),
      );
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      await pushed;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      picker.complete();
      await tester.pumpAndSettle();
      expect(store.prepares, 0);
      expect(tester.widget<ListTile>(paperControl('choice')).enabled, isTrue);
    },
  );

  testWidgets('a picker failure while paused leaves the row usable on return', (
    tester,
  ) async {
    final picker = Completer<void>();
    final store = BackdropFixture()
      ..picked = first
      ..waitForPicker = picker.future;
    await _options(tester, store);
    await _tap(tester, 'choice');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    picker.completeError(BackdropIssue.unavailable);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(paperControl('choice')).enabled, isTrue);
    expect(store.prepares, 0);
  });

  testWidgets(
    'only the exact preview can be approved and failures preserve the saved image',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'first'
        ..bytes = first
        ..picked = first;
      await _options(tester, store);
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      final stale = tester
          .widget<FilledButton>(paperControl('apply'))
          .onPressed!;
      await _tap(tester, 'cancel');
      store
        ..picked = second
        ..writeError = StateError('private');
      await _tap(tester, 'choice');
      await waitForPaper(tester, 'preview');
      stale();
      await tester.pump();
      expect(store.writes, isEmpty);
      await _tap(tester, 'apply');
      expect(store.writes, [('first', second)]);
      expect(store.bytes, same(first));
      expect(find.textContaining('private'), findsNothing);
      await _tap(tester, 'retry');
      expect(store.writes, hasLength(1));
      expect(paperControl('apply'), findsNothing);
      expect(paperControl('remove'), findsOneWidget);
    },
  );

  testWidgets(
    'cropped dark, light and transparent areas stay legible without touching the image cache',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'saved'
        ..bytes = first;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      final cache = PaintingBinding.instance.imageCache;
      final size = cache.currentSize;
      await _read(tester, settings);
      await waitForPaper(tester, 'image');
      for (final (paper, requested) in [
        (0xffffffff, 0xff000000),
        (0xff000000, 0xffffffff),
        (0xff405a61, 0xffffffff),
        (0xffaaaaaa, 0xff777777),
        (0xff777777, 0xff777777),
      ]) {
        await settings.saveReaderOptions(
          ReaderOptions(paper: paper, ink: requested),
        );
        await tester.pumpAndSettle();
        final layer = tester.widget<DecoratedBox>(paperControl('veil'));
        final tint = (layer.decoration as BoxDecoration).color!;
        final body = tester.element(find.byType(ChapterBody).first);
        final ink = DefaultTextStyle.of(body).style.color!;
        final colors = Theme.of(body).colorScheme;
        expect(colors.primary, ink);
        expect(colors.onPrimary, Color(paper));
        for (final source in [Colors.white, Colors.black, Color(paper)]) {
          final bg = Color.alphaBlend(tint, source).computeLuminance() + .05;
          final fg = ink.computeLuminance() + .05;
          expect(bg > fg ? bg / fg : fg / bg, greaterThanOrEqualTo(4.5));
        }
      }
      expect(cache.currentSize, size);
      expect(store.reads, ['saved']);
      expect(
        find.ancestor(
          of: paperControl('image'),
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );
      expect(
        find.ancestor(
          of: paperControl('image'),
          matching: find.byType(ExcludeSemantics),
        ),
        findsWidgets,
      );
    },
  );

  testWidgets(
    'a late decode leaves the page controller and chapter mounted, with no pending image layer',
    (tester) async {
      final response = Completer<Uint8List>();
      final store = BackdropFixture()
        ..current = 'first'
        ..waitForRead = response.future;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.paged),
      );
      await _read(tester, settings);
      expect(store.reads, ['first']);
      expect(paperControl('veil'), findsNothing);
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller;
      final chapter = tester.state(find.byType(ChapterBody).first);
      response.complete(first);
      await waitForPaper(tester, 'image');
      await tester.pumpAndSettle();
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller,
        same(controller),
      );
      expect(tester.state(find.byType(ChapterBody).first), same(chapter));
    },
  );

  testWidgets(
    'reader retries a transient read on return and retains its saved revision',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'first'
        ..bytes = first
        ..readError = BackdropIssue.failed;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await _read(tester, settings);
      expect(store.reads, ['first']);
      expect(paperControl('image'), findsNothing);
      expect(find.byType(ChapterBody), findsOneWidget);
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      await tapVisible(tester, find.text(labels.settings));
      store.readError = null;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await waitForPaper(tester, 'image');
      expect(store.reads, ['first', 'first']);
      expect(store.removes, isEmpty);
      expect(store.writes, isEmpty);
    },
  );

  testWidgets(
    'one decorative crop survives mode changes and hides for E-Ink, OLED and high contrast',
    (tester) async {
      final store = BackdropFixture()
        ..current = 'old'
        ..bytes = first;
      final settings = ReadingPreferences(null, backdrop: store);
      addTearDown(settings.dispose);
      await _read(tester, settings);
      await waitForPaper(tester, 'image');
      final photo = tester.widget<RawImage>(paperControl('image'));
      expect(photo.fit, BoxFit.cover);
      for (final mode in ReadingMode.values) {
        await settings.saveReaderOptions(
          settings.readerOptions.copyWith(mode: mode),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<RawImage>(paperControl('image')).image,
          same(photo.image),
        );
      }
      expect(store.reads, ['old']);
      for (final palette in [Palette.ink, Palette.oled]) {
        await settings.update(palette: palette);
        await tester.pumpAndSettle();
        expect(paperControl('image'), findsNothing);
      }
      final accessibility = tester.binding.platformDispatcher;
      accessibility.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      addTearDown(accessibility.clearAccessibilityFeaturesTestValue);
      await settings.update(palette: Palette.system);
      await tester.pumpAndSettle();
      expect(paperControl('image'), findsNothing);
      accessibility.clearAccessibilityFeaturesTestValue();
      await tester.pumpAndSettle();
      await waitForPaper(tester, 'image');
      expect(store.removes, isEmpty);
      expect(store.reads, ['old', 'old']);
    },
  );
}
