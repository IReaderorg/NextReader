import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import 'catalog.dart';

/// Also encloses the nested navigator so storage cleanup sees only this shelf.
class DownloadFixture extends StatefulWidget {
  const DownloadFixture({super.key, required this.sample, required this.child});
  final Preview sample;
  final Widget child;

  @override
  State<DownloadFixture> createState() => _DownloadFixtureState();
}

class _DownloadFixtureState extends State<DownloadFixture> {
  SourceLibrary? service;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = context.l10n;
    if (service == null) {
      final library = PreviewLibrary(empty: true);
      final offline = _Offline();
      service = SourceLibrary(
        library,
        SourceRegistry(offline),
        offline,
        _Queue(library, widget.sample, s),
      );
    }
  }

  @override
  void dispose() {
    service?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      DownloadScope(downloads: service!, child: widget.child);
}

class _Offline implements SourceRepository, Catalog {
  @override
  Future<List<InstalledSource>> load() async => const [];

  @override
  Future<void> save(List<InstalledSource> entries) async =>
      throw UnsupportedError('save');

  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => const [];

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async =>
      throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<String> read(Source source, RemoteChapter chapter) async =>
      throw const DownloadException(DownloadIssue.unavailable);
}

/// Only user actions advance this scene. No jobs, polling clocks, or network.
class _Queue implements DownloadStore {
  _Queue(PreviewLibrary library, Preview sample, AppStrings s)
    : scene = sample.scene,
      ready = _seed(library, sample, s);

  final Future<List<DownloadJob>> ready;
  final Scene scene;
  bool retried = false;
  int revision = 0;
  List<DownloadJob>? jobs;

  static Future<List<DownloadJob>> _seed(
    PreviewLibrary library,
    Preview sample,
    AppStrings s,
  ) async {
    if (sample.scene == Scene.empty) return [];
    final result = <DownloadJob>[];
    for (final (title, state) in [
      (
        sample.title(s),
        sample.scene == Scene.offline
            ? DownloadState.paused
            : DownloadState.queued,
      ),
      if (sample.scene == Scene.partial)
        (s.playgroundSampleChapter, DownloadState.failed),
    ]) {
      final book = await library.saveBook(title, s.playgroundSampleAuthor, [
        for (int i = 0; i < 12; i++)
          (
            title: s.playgroundSampleChapter,
            text: i < 4 ? s.playgroundSampleProse : '',
          ),
      ]);
      result.add(
        DownloadJob(
          bookId: book.id,
          title: book.title,
          total: book.count,
          completed: 4,
          state: state,
          failure: state == DownloadState.failed
              ? DownloadFailure.network
              : null,
        ),
      );
    }
    return result;
  }

  @override
  Future<DownloadSnapshot> load() async {
    if (scene == Scene.loading) return Completer<DownloadSnapshot>().future;
    if (scene == Scene.error && !retried) {
      retried = true;
      throw const DownloadException(DownloadIssue.unavailable);
    }
    jobs ??= await ready;
    return DownloadSnapshot(revision: revision, jobs: jobs!);
  }

  @override
  Future<DownloadSnapshot?> poll(int revision) async => null;

  @override
  Future<DownloadSnapshot> control(
    DownloadAction operation, {
    int? bookId,
  }) async {
    final current = await load();
    final result = <DownloadJob>[];
    for (final job in current.jobs) {
      if ((bookId != null && bookId != job.bookId) ||
          (operation == DownloadAction.retryFailed &&
              job.state != DownloadState.failed)) {
        result.add(job);
      } else if (operation != DownloadAction.cancel) {
        result.add(
          DownloadJob(
            bookId: job.bookId,
            title: job.title,
            total: job.total,
            completed: job.completed,
            state: operation == DownloadAction.pause
                ? DownloadState.paused
                : DownloadState.queued,
          ),
        );
      }
    }
    jobs = result;
    revision++;
    return load();
  }

  @override
  Future<DownloadSnapshot> work() => load();

  @override
  Future<DownloadSnapshot> add(int bookId, List<int> chapters) async =>
      throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSnapshot> repair(
    int bookId,
    List<ChapterHealthRepair> chapters,
  ) async => throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSelection> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  }) async => throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters) async =>
      throw const DownloadException(DownloadIssue.unavailable);
}
