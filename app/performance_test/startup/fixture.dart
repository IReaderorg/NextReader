import 'dart:io';

import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/bridge/platform_paths.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';
import 'package:nextreader/features/storage/data/native_folders.dart';
import 'package:nextreader/platform/server_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fixtures.dart';
import 'upgrade.dart';

const books = 24;
const perBook = 3;
const paragraphs = 420;
const author = 'Mariner';

String passage(int index) => 'Passage ${index + 1}';
String prefix(int id, int index) => '${shelfVolume(id)} · ${passage(index)}\n';

/// Keep the cross-language failure report to fixed, non-personal stage names.
enum Step {
  engine,
  path,
  open,
  preferences,
  setup,
  save,
  reopen,
  verify,
  upgrade,
  newer,
  health,
  missing,
  totals,
  incomplete,
  compare,
  seal,
  launch,
  shelf,
  book,
  read,
  back,
  home,
  timing,
  warm,
  visibility,
}

typedef Mark = void Function(Step);

/// A previous run can resume only a verified prefix, never an unknown library.
int fixtureSize(
  LibraryDiagnostics diagnostics, {
  required bool allowPartial,
  Mark? mark,
}) {
  Never reject(Step step) {
    mark?.call(step);
    throw StateError('fixture');
  }

  if (diagnostics.status != LibraryHealth.healthy) {
    reject(switch (diagnostics.status) {
      LibraryHealth.needsUpgrade => Step.upgrade,
      LibraryHealth.newerSchema => Step.newer,
      LibraryHealth.missing => Step.missing,
      _ => Step.health,
    });
  }
  final counts = diagnostics.counts;
  if (counts == null ||
      counts.books < 0 ||
      counts.books > books ||
      counts.chapters != counts.books * perBook ||
      counts.downloadedChapters != counts.chapters ||
      counts.linkedBooks != 0 ||
      counts.queuedDownloads != 0) {
    reject(Step.totals);
  }
  if (!allowPartial && counts.books != books) reject(Step.incomplete);
  return counts.books;
}

/// Only known lab schemas may advance to review on a private copy.
bool reviewableStartupFixture(LibraryDiagnostics diagnostics) =>
    diagnostics.status == LibraryHealth.needsUpgrade &&
    (diagnostics.schemaVersion == 23 || diagnostics.schemaVersion == 24);

/// Seed and verify in separate processes, outside all timed launches.
/// Every record crosses the regular native repository and Rust SQLite owner.
Future<void> prepareFixture({
  required bool seed,
  required bool existing,
  required Future<bool> Function(String) expectedLocation,
  required Mark mark,
}) async {
  mark(Step.engine);
  await ensureEngine();
  mark(Step.path);
  final path = await libraryDatabasePath();
  if (!await expectedLocation(path)) throw StateError('scope');
  final library = NativeLibrary(database: path);
  final content = prose(paragraphs);
  Chapter chapter(int id, int index) =>
      (title: passage(index), text: prefix(id, index) + content);

  Future<void> verify(NativeLibrary target, int size) async {
    mark(Step.open);
    final rows = await target.books();
    mark(Step.compare);
    if (rows.length != size ||
        rows.map((book) => book.id).toSet().length != size) {
      throw StateError('shelf');
    }
    for (final book in rows) {
      if (book.id < 1 ||
          book.id > size ||
          book.title != shelfVolume(book.id) ||
          book.author != author) {
        throw StateError('identity');
      }
      final chapters = await target.contents(book.id);
      if (chapters.length != perBook) throw StateError('chapter count');
      for (var i = 0; i < perBook; i++) {
        if (!chapters[i].available ||
            await target.read(book.id, i) != chapter(book.id, i)) {
          throw StateError('chapter');
        }
      }
    }
  }

  Future<int> checkExisting(
    NativeLibrary target, {
    bool migrate = false,
  }) async {
    if (migrate) {
      mark(Step.upgrade);
      await target.books();
    }
    mark(Step.verify);
    final diagnostics = await target.libraryDiagnostics(checkIntegrity: true);
    if (!migrate && reviewableStartupFixture(diagnostics)) {
      mark(Step.upgrade);
      final expected = await reviewStartupCopy(File(path), (copy) async {
        final staged = NativeLibrary(database: copy.path);
        try {
          return await checkExisting(staged, migrate: true);
        } finally {
          await staged.releaseIdleConnections();
        }
      });
      final actual = await checkExisting(target, migrate: true);
      if (expected != actual) throw StateError('changed');
      return actual;
    }
    final size = fixtureSize(diagnostics, allowPartial: seed, mark: mark);
    await verify(target, size);
    return size;
  }

  try {
    if (!existing && !seed) {
      mark(Step.missing);
      throw StateError('missing');
    }
    final size = existing ? await checkExisting(library) : 0;
    if (!existing) await verify(library, size);
    mark(Step.preferences);
    configureServerPreferences();
    final preferences = await SharedPreferences.getInstance();
    final setup = createStorage(preferences);
    mark(Step.setup);
    if (seed && size == 0 && preferences.getKeys().isEmpty) {
      await setup.complete(cloudSync: false, shareTranslations: false);
    }
    if (!setup.completed ||
        setup.label != null ||
        setup.cloudSync ||
        setup.shareTranslations) {
      throw StateError('setup');
    }
    if (seed) {
      mark(Step.save);
      for (var id = size + 1; id <= books; id++) {
        final saved = await library.saveBook(
          shelfVolume(id),
          author,
          List.generate(perBook, (i) => chapter(id, i)),
        );
        if (saved.id != id) throw StateError('identity');
      }
      mark(Step.reopen);
      await library.releaseIdleConnections();
      await verify(library, books);
    }
  } finally {
    await library.releaseIdleConnections();
  }
}
