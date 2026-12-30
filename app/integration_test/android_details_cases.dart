import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/bridge/native_library.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/reader/presentation/reader_navigation.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';

import '../test/downloads/queue_probe.dart';
import '../test/downloads/source_library_test.dart' show Store, TestCatalog;
import '../test/sources/fixtures.dart';

class _Chapters extends TestCatalog {
  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    final line = await super.read(source, chapter);
    return '$line by the water.\n\n' * 72;
  }
}

Finder _button(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

Finder _icon(String label) => find.byWidgetPredicate(
  (w) => w is IconButton && w.tooltip == label,
  description: 'icon button "$label"',
);

const _viewport = Key('details-phone');

/// Use the real Android bridge and a new, disposable library for each journey.
/// Only the catalog, installed source and download worker are synthetic.
class _Phone {
  _Phone(this.tester, this.database)
    : library = NativeLibrary(database: database);

  final WidgetTester tester;
  final String database;
  final NativeLibrary library;
  final catalog = _Chapters()..release.complete();
  final queue = QueueProbe();
  late final AppStrings labels;

  static Future<_Phone> create(WidgetTester tester) async {
    // The binding clears the foreground state between probe cases.
    if (tester.binding.lifecycleState == null) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    final dir = await Directory.systemTemp.createTemp('omnira-details-');
    addTearDown(() => dir.delete(recursive: true));
    final phone = _Phone(tester, '${dir.path}/library.sqlite3');
    addTearDown(phone.library.releaseIdleConnections);
    return phone;
  }

  Future<void> show({required double width, String language = 'en'}) async {
    final preferences = ReadingPreferences(null);
    addTearDown(preferences.dispose);
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final downloads = SourceLibrary(library, registry, catalog, queue);
    addTearDown(downloads.dispose);
    await tester.pumpWidget(
      DownloadScope(
        downloads: downloads,
        child: ReadingScope(
          preferences: preferences,
          child: MaterialApp(
            locale: Locale(language),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            theme: ReaderDesign.theme(Palette.night, Brightness.dark),
            // Constrain the navigator too, including dialogs and reader routes.
            // Never change the device's orientation, font size or view metrics.
            builder: (context, child) {
              final media = MediaQuery.of(context);
              final size = Size(
                math.min(width, media.size.width),
                math.min(760.0, media.size.height),
              );
              return Align(
                alignment: Alignment.topCenter,
                child: SizedBox.fromSize(
                  key: _viewport,
                  size: size,
                  child: MediaQuery(
                    data: media.copyWith(size: size),
                    child: child!,
                  ),
                ),
              );
            },
            home: DetailsPage(
              match: (source: testSource, book: catalog.book),
              onSave: downloads.save,
            ),
          ),
        ),
      ),
    );
    await ready(find.byType(BookHeader));
    final context = tester.element(find.byType(DetailsPage));
    labels = context.l10n;
    expect(Localizations.localeOf(context).languageCode, language);
    final size = tester.getSize(find.byType(Scaffold));
    expect(size, MediaQuery.sizeOf(context));
    expect(size.width, inInclusiveRange(320.0, width));
    expect(size.height, greaterThan(size.width));
  }

  Future<void> ready(Finder target) async {
    final deadline = tester.binding.clock.fromNowBy(
      const Duration(seconds: 10),
    );
    do {
      await tester.pump(const Duration(milliseconds: 50));
    } while (target.evaluate().isEmpty &&
        tester.binding.clock.now().isBefore(deadline));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(target, findsOneWidget);
  }

  Future<void> tap(Finder target) async {
    await ready(target);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    final rect = tester.getRect(target);
    expect(rect.width, greaterThanOrEqualTo(48.0), reason: '$target');
    expect(rect.height, greaterThanOrEqualTo(48.0), reason: '$target');
    expect(tester.getRect(find.byKey(_viewport)).intersect(rect), rect);
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pump();
  }

  Future<void> openChapter(int index) async {
    final row = find.widgetWithText(ListTile, catalog.chapters[index].title);
    if (row.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        row,
        180,
        scrollable: find
            .descendant(
              of: find.byType(DetailsPage),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
        maxScrolls: 8,
      );
    }
    await tap(row);
  }

  Future<void> reader(int index, String passage) async {
    await ready(
      find.byWidgetPredicate(
        (w) => w is ChapterBody && w.text.contains(passage),
        description: 'expected chapter prose',
      ),
    );
    expect(find.byType(ReaderTopBar), findsOneWidget);
    final bar = tester.widget<ReaderNavigationBar>(
      find.byType(ReaderNavigationBar),
    );
    expect(
      (bar.index, bar.count, bar.chapterTitle),
      (index, catalog.chapters.length, catalog.chapters[index].title),
    );
  }

  Future<void> reviewRemoval() async {
    await tap(_button(labels.bookRemove));
    await ready(find.text(labels.bookRemoveTitle));
    expect(
      find.text(labels.bookRemoveBody(catalog.book.title)),
      findsOneWidget,
    );
  }

  Future<NativeLibrary> reopen() async {
    expect(queue.adds, isEmpty);
    expect(queue.starts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await library.releaseIdleConnections();
    final reopened = NativeLibrary(database: database);
    addTearDown(reopened.releaseIdleConnections);
    return reopened;
  }
}

void androidDetailsCases() {
  testWidgets(
    'Android catalog chapters turn in the reader without adding a book',
    (tester) async {
      final phone = await _Phone.create(tester);
      await phone.show(width: 320);
      final s = phone.labels;
      await phone.ready(_button(s.addToLibrary));
      expect(_icon(s.bookFavorite), findsNothing);
      expect(_button(s.bookRemove), findsNothing);

      await phone.openChapter(0);
      await phone.reader(0, 'Read Spring');
      expect(_icon(s.readerSearchChapter), findsOneWidget);
      expect(find.byTooltip(s.bookPreferences), findsOneWidget);
      expect(_icon(s.readerBookmarkChapter), findsNothing);
      expect(await phone.library.books(), isEmpty);

      await phone.tap(_icon(s.nextChapter));
      await phone.reader(1, 'Read Summer');
      await phone.tap(_icon(s.previousChapter));
      await phone.reader(0, 'Read Spring');
      expect(phone.catalog.calls, ['Spring', 'Summer', 'Spring']);
      await tester.binding.handlePopRoute();
      await phone.ready(_button(s.addToLibrary));
      expect(_button(s.catalogOpenLibrary), findsNothing);
      final reopened = await phone.reopen();
      expect(await reopened.books(), isEmpty);
      expect(await reopened.linkedIds(), isEmpty);
    },
  );

  testWidgets(
    'Android add and favorite are separate, reversible catalog actions',
    (tester) async {
      final phone = await _Phone.create(tester);
      await phone.show(width: 320);
      final s = phone.labels;
      await phone.tap(_button(s.addToLibrary));
      await phone.ready(_button(s.catalogOpenLibrary));
      final saved = (await phone.library.books()).single;
      expect((saved.favorite, saved.downloaded), (false, 0));
      expect(_button(s.addToLibrary), findsNothing);
      expect(_button(s.bookRemove), findsOneWidget);

      await phone.tap(_icon(s.bookFavorite));
      await phone.ready(_icon(s.bookUnfavorite));
      expect(
        tester.widget<IconButton>(_icon(s.bookUnfavorite)).isSelected,
        isTrue,
      );
      expect((await phone.library.books()).single.favorite, isTrue);
      await phone.tap(_icon(s.bookUnfavorite));
      await phone.ready(_icon(s.bookFavorite));
      expect(
        tester.widget<IconButton>(_icon(s.bookFavorite)).isSelected,
        isFalse,
      );
      final current = (await phone.library.books()).single;
      expect((current.id, current.favorite), (saved.id, false));
      expect(await phone.library.linkedIds(), [saved.id]);

      await phone.reviewRemoval();
      await phone.tap(_button(s.remove));
      await phone.ready(_button(s.addToLibrary));
      expect(_button(s.bookRemove), findsNothing);
      expect(_icon(s.bookFavorite), findsNothing);
      expect(phone.catalog.calls, isEmpty);
      final reopened = await phone.reopen();
      expect(await reopened.books(), isEmpty);
      expect(await reopened.linkedIds(), isEmpty);
    },
  );

  testWidgets(
    'Android saved details open local prose and remove only the reviewed book',
    (tester) async {
      final phone = await _Phone.create(tester);
      final library = phone.library;
      final other = await library.saveBook('Inland', 'Artist', [
        (title: 'Summer', text: 'Other local copy.'),
      ]);
      await library.position(other.id, 0, .625);
      await library.bookmark(other.id, 0, true);
      final saved = await library.linkSource(
        testSource.id,
        phone.catalog.current,
      );
      final chapter = phone.catalog.chapters[1];
      const line = 'Summer in the offline edition.';
      final text = List.filled(48, line).join('\n\n');
      await library.storeLinked(saved.id, 0, 1, chapter.url, text);
      await library.position(saved.id, 1, .375);
      await library.bookmark(saved.id, 1, true);
      await library.favorite(saved.id, true);
      await library.releaseIdleConnections();

      await phone.show(width: 360, language: 'es');
      final s = phone.labels;
      await phone.ready(_icon(s.bookUnfavorite));
      await phone.reviewRemoval();
      await phone.tap(_button(s.cancel));
      await phone.ready(_button(s.catalogOpenLibrary));
      final kept = (await library.books()).singleWhere((b) => b.id == saved.id);
      expect((kept.favorite, kept.chapter, kept.progress), (true, 1, .375));
      expect((await library.contents(saved.id))[1].bookmarked, isTrue);
      expect((await library.read(saved.id, 1)).text, text);

      await phone.openChapter(1);
      await phone.reader(1, line);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect((reader.book.id, reader.start), (saved.id, 1));
      expect(_icon(s.readerRemoveBookmark), findsOneWidget);
      await tester.binding.handlePopRoute();
      await phone.tap(_button(s.catalogOpenLibrary));
      await phone.ready(find.byType(BookPage));
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, saved.id);
      await phone.ready(_button(s.bookRemove));

      // On a compact toolbar the same saved-book action moves into the menu.
      final heart = _icon(s.bookUnfavorite);
      if (heart.evaluate().isNotEmpty) {
        await phone.tap(heart);
        await phone.ready(_icon(s.bookFavorite));
      } else {
        await phone.tap(_icon(s.bookActions));
        await phone.tap(find.widgetWithText(ListTile, s.bookUnfavorite));
        await phone.ready(
          find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.tooltip == s.bookActions &&
                w.onPressed != null,
          ),
        );
      }
      await tester.binding.handlePopRoute();
      await phone.ready(_icon(s.bookFavorite));
      expect(await library.linkedIds(), [saved.id]);
      expect((await library.shelfPage([saved.id])).single.favorite, isFalse);
      expect((await library.contents(saved.id))[1].bookmarked, isTrue);

      await phone.tap(_button(s.catalogOpenLibrary));
      await phone.ready(find.byType(BookPage));
      await phone.reviewRemoval();
      await phone.tap(_button(s.remove));
      await phone.ready(_button(s.addToLibrary));
      expect(find.byType(BookPage), findsNothing);
      expect(phone.catalog.calls, isEmpty);

      final reopened = await phone.reopen();
      expect(await reopened.linkedIds(), isEmpty);
      final survivor = (await reopened.books()).single;
      expect((survivor.id, survivor.progress), (other.id, .625));
      expect((await reopened.contents(other.id)).single.bookmarked, isTrue);
      expect((await reopened.read(other.id, 0)).text, 'Other local copy.');
    },
  );
}
