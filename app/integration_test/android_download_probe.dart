// Standalone debug entry point for the disposable Android probe only.
// It deliberately has no regular app bootstrap or fallback queue worker.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show debugPrintSynchronously, kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:omnira/bridge/api_client.dart' as api;
import 'package:omnira/bridge/engine.dart';
import 'package:omnira/bridge/native_library.dart';
import 'package:omnira/features/downloads/data/engine_downloads.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/library/domain/library_diagnostics.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/features/sources/data/wasm_backend_native.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:path_provider/path_provider.dart';

const _run = String.fromEnvironment('OMNIRA_PROBE_ID');
const _source = 'test.fixture.novel';
const _origin = 'https://fixture.example.test';
const _chapters = 96;
const _defaultDelay = 2000;
const _restartDelay = 500;
const _ready = 'omnira-download-ready-1';

void _check(bool ok) {
  if (!ok) throw const FormatException();
}

Future<FileSystemEntityType> _kind(String path) =>
    FileSystemEntity.type(path, followLinks: false);

Future<String> _small(File file) async {
  _check(await _kind(file.path) == FileSystemEntityType.file);
  final length = await file.length();
  _check(length > 0 && length <= 1024);
  return utf8.decode(
    await file
        .openRead(0, length)
        .fold<List<int>>(<int>[], (bytes, chunk) => bytes..addAll(chunk)),
  );
}

enum _Boot { entry, binding, directories, cache, ticket, connected, failed }

void _boot(_Boot stage) =>
    debugPrintSynchronously('Omnira jobs $_run ${stage.name}');

Future<void> main() async {
  if (!kDebugMode ||
      !Platform.isAndroid ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(_run)) {
    return;
  }
  _boot(_Boot.entry);
  WidgetsFlutterBinding.ensureInitialized();
  _boot(_Boot.binding);
  runApp(const SizedBox.shrink());
  _Host? host;
  _Probe? probe;
  try {
    final files = await getApplicationSupportDirectory();
    final cache = await getTemporaryDirectory();
    _boot(_Boot.directories);
    final path = await files.resolveSymbolicLinks();
    _check(
      RegExp(r'^/data/(user/0|data)/dev\.omnira\.app\.probe\.jobs/files$')
          .hasMatch(path),
    );
    _boot(_Boot.cache);
    _check(
      await cache.resolveSymbolicLinks() ==
          '${Directory(path).parent.path}/cache',
    );
    final ticket = File('${cache.path}/download-$_run.json');
    _boot(_Boot.ticket);
    final client = _Host(
      cache,
      jsonDecode(await _small(ticket)) as Map<String, dynamic>,
    );
    await ticket.delete();
    _boot(_Boot.connected);
    host = client;
    probe = _Probe(files, client);
    final remaining = await probe.exercise();
    await client.complete(remaining);
  } catch (_) {
    if (host == null) _boot(_Boot.failed);
    // No stack trace, paths, response data or keys in stdout or logcat.
    try {
      await probe?.revokeIfOwned();
    } catch (_) {
      // An uncertain installation or selection is left for manual review.
    }
    try {
      await host?.complete(null);
    } catch (_) {
      // The launcher has an independent deadline if the channel was lost.
    }
  }
}

enum _Stage {
  profile,
  engine,
  fixture,
  handoff,
  library,
  scheduling,
  checkpoint,
  reopen,
  reopenQueue,
  reopenMissing,
  reopenBound,
  reopenChapters,
  reopenPoll,
  reopenIdle,
  reopenPartial,
  offline,
  resume,
  dispatch,
  resuming,
  failed,
  paused,
  content,
  finish,
  cleanup,
}

final class _Host {
  _Host(this.cache, Map<String, dynamic> data)
    : phase = data['phase'] as String,
      owner = data['owner'] as String,
      digest = data['sha256'] as String,
      receipt = data['receipt'] as String,
      maximum = data['maximum'] as int {
    final hex = RegExp(r'^[0-9a-f]{64}$');
    _check(data['run'] == _run && data.length == 6);
    _check(maximum >= 32 && maximum < _chapters);
    _check(phase == 'seed' || phase == 'recover' || phase == 'finish');
    _check(RegExp(r'^[0-9a-f]{32}$').hasMatch(owner));
    _check((owner != _run) == (phase == 'finish'));
    _check(hex.hasMatch(digest) && hex.hasMatch(receipt));
  }

  final Directory cache;
  final String phase, owner, digest, receipt;
  final int maximum;
  _Stage stage = _Stage.profile;

  Future<Uint8List> fixture() async {
    _check(phase == 'seed');
    final file = File('${cache.path}/download-$_run.wasm');
    _check(await _kind(file.path) == FileSystemEntityType.file);
    final length = await file.length();
    _check(length > 0 && length <= 8 * 1024 * 1024);
    final bytes = BytesBuilder(copy: false);
    await file.openRead(0, length).forEach(bytes.add);
    _check(bytes.length == length);
    // Source inspection verifies the exact digest before installation.
    return bytes.takeBytes();
  }

  Future<void> complete(int? remaining) async {
    final file = File('${cache.path}/download-$_run-$phase.reply');
    await file.create(exclusive: true);
    final status = remaining == null
        ? 'failure:${stage.name}'
        : '$pid:$remaining';
    await file.writeAsString('$receipt:$phase:$status\n', flush: true);
  }
}

typedef _Selection = ({int active, int paused, int cancelled, int? completed});

final class _Probe {
  _Probe(this.files, this.host);
  final Directory files;
  final _Host host;
  String get _active => 'active:${host.owner}';
  final library = NativeLibrary();
  final backend = NativeWasmBackend();
  _Selection? owned;
  late final marker = File('${files.path}/.download-probe-owner');
  late final queue = EngineDownloads(
    sources: backend,
    schedule: () async {
      if (host.stage == _Stage.resume) host.stage = _Stage.dispatch;
      _check(await platformNotificationBridge.scheduleDownloadQueue());
      return true;
    },
  );

  Future<int> exercise() async {
    final fresh = await _kind(marker.path) == FileSystemEntityType.notFound;
    if (fresh) {
      _check(host.phase == 'seed');
      for (final name in ['library.sqlite3', 'wasm_sources']) {
        _check(
          await _kind('${files.path}/$name') == FileSystemEntityType.notFound,
        );
      }
    } else {
      _check(await _small(marker) == (host.phase == 'seed' ? _ready : _active));
      _check(
        await _kind('${files.path}/library.sqlite3') ==
            FileSystemEntityType.file,
      );
      _check(
        await _kind('${files.path}/wasm_sources') ==
            FileSystemEntityType.directory,
      );
    }
    host.stage = _Stage.engine;
    await ensureEngine();
    _check(await platformNotificationBridge.supportsDownloadScheduling());
    final policy = await platformSettingsStore.load();
    if (host.phase == 'finish') {
      return _finishInterrupted();
    }
    if (host.phase != 'seed') {
      _check(
        policy.backgroundDownloadScheduling &&
            policy.backgroundSchedulingApproved &&
            policy.wifiOnlyDownloads &&
            !policy.downloadProgressNotifications &&
            !policy.downloadCompleteNotifications,
      );
      return _recover();
    }
    _check(!policy.backgroundSchedulingApproved);
    if (!fresh) {
      host.stage = _Stage.reopen;
      await _empty(upgradeOwnedProfile: true);
    } else {
      await marker.create(exclusive: true);
    }
    await marker.writeAsString(_active, flush: true);
    if (fresh) _check(await queue.delay() == _defaultDelay);
    return _seed();
  }

  Future<void> _empty({bool upgradeOwnedProfile = false}) async {
    var view = await library.libraryDiagnostics(checkIntegrity: true);
    if (upgradeOwnedProfile && view.status == LibraryHealth.needsUpgrade) {
      // Only a signed, previously completed probe can reach this branch.
      // Diagnostics are read-only. Use the normal engine open to migrate,
      // then require the same empty, consistent profile as on a fresh run.
      _check((await library.books()).isEmpty);
      view = await library.libraryDiagnostics(checkIntegrity: true);
    }
    _check(
      view.status == LibraryHealth.healthy &&
          view.counts?.books == 0 &&
          view.counts?.chapters == 0 &&
          view.counts?.queuedDownloads == 0,
    );
    _check((await backend.load()).isEmpty && (await queue.load()).jobs.isEmpty);
  }

  Future<void> _policy(bool enabled) async {
    final prior = await platformSettingsStore.load();
    _check(prior.backgroundSchedulingApproved != enabled);
    final s = await AppStrings.load(
      WidgetsBinding.instance.platformDispatcher.locale,
    );
    await platformNotificationBridge.applyDownloadSettings(
      platformSettingsStore,
      prior,
      prior.copyWith(
        backgroundDownloadScheduling: enabled,
        backgroundSchedulingApproved: enabled,
        downloadProgressNotifications: false,
        downloadCompleteNotifications: false,
        wifiOnlyDownloads: true,
        chargingOnlyBackground: false,
        pauseOnLowBattery: false,
      ),
      labels: (
        channel: s.downloads,
        running: s.optionsDownloadRunning,
        done: s.optionsDownloadDone,
        pause: s.downloadPauseAll,
        paused: s.downloadPausedAll,
        resume: s.downloadResumeAll,
        cancel: s.cancelDownload,
      ),
    );
    _check(
      (await platformSettingsStore.load()).backgroundSchedulingApproved ==
          enabled,
    );
  }

  Future<void> revokeIfOwned() async {
    if (owned != null &&
        await _selection() == owned &&
        (await platformSettingsStore.load()).backgroundSchedulingApproved) {
      await _policy(false);
    }
  }

  Uri _chapter(int i) => Uri.parse('$_origin/csr-challenge/${host.owner}/$i');
  Uri _book(int start) => Uri.parse('$_origin/book/${host.owner}/$start');

  Future<int> _link(int first, int count) async {
    final book = await library.linkSource(_source, (
      book: (title: 'Probe $first', author: 'Fixture', url: _book(first)),
      genres: null,
      publicationStatus: null,
      summary: '',
      chapters: [
        for (var i = first; i < first + count; i++)
          (title: 'Page $i', uploadedAtMs: null, url: _chapter(i)),
      ],
    ));
    return book.id;
  }

  Future<void> _checkSource() async {
    final entry = (await backend.load()).single;
    final source = entry.source;
    _check(
      entry.enabled &&
          entry.repository == null &&
          source.id == _source &&
          source.version == 1 &&
          !source.adult &&
          source.sha256 == host.digest &&
          source.origins.single == _origin &&
          source.coverOrigins.isEmpty,
    );
  }

  Future<_Selection> _selection() async {
    _check(await _small(marker) == _active);
    await _checkSource();
    final books = await library.books();
    // Only an interrupted older build can own the three-book fixture.
    final legacy = host.phase == 'finish' && books.length == 3;
    _check(legacy || books.length == 4);
    Future<int> verify(int first, int count) async {
      final id = books.singleWhere((b) => b.title == 'Probe $first').id;
      final linked = (await library.linkedBook(id))!;
      final details = linked.details;
      _check(
        linked.sourceId == _source &&
            details.book.url == _book(first) &&
            details.book.author == 'Fixture' &&
            details.chapters.length == count,
      );
      for (var i = 0; i < count; i++) {
        _check(details.chapters[i].url == _chapter(first + i));
      }
      return id;
    }

    return (
      active: await verify(0, _chapters),
      paused: await verify(_chapters, 1),
      cancelled: await verify(_chapters + 1, 1),
      completed: legacy ? null : await verify(_chapters + 2, 1),
    );
  }

  // The probe never posts notifications or requests permission. Exercise
  // the foreground notice action against the real reviewed Rust queue.
  Future<void> _notice(int book, DownloadAction action) async {
    final state = action == DownloadAction.resume
        ? DownloadState.paused
        : DownloadState.queued;
    final view = DownloadQueue(queue);
    try {
      await view.load();
      _check(view.jobs.singleWhere((j) => j.state == state).bookId == book);
      await view.controlNotice(
        revision: view.revision,
        state: state,
        action: action,
        current: () => owned != null,
      );
      _check(view.supportsReviewedControls && view.issue == null);
    } finally {
      view.dispose();
    }
  }

  Future<int> _seed() async {
    host.stage = _Stage.fixture;
    final wasm = await host.fixture();
    final preview = await backend.inspectLocalWasm(wasm);
    _check(
      preview.id == _source &&
          preview.version == 1 &&
          !preview.adult &&
          preview.baseUrls.single == _origin &&
          preview.sha256 == host.digest,
    );
    await backend.installLocalWasm(
      wasm,
      approvedOrigins: const [_origin],
      coverOrigins: const [],
    );
    await _checkSource();
    host.stage = _Stage.handoff;
    final dir = await backend.sourceDirectory;
    Future<void> cachePage(String url, String body) async {
      final receipt = await api.wasmSourceBeginWebview(
        dir: dir,
        sourceId: _source,
        url: url,
      );
      await api.wasmSourceCacheWebviewChecked(
        dir: dir,
        sourceId: _source,
        url: url,
        finalUrl: url,
        body: body,
        cookies: const [],
        receipt: receipt,
      );
    }

    // Exercise both native filter calls on the installed guest. Its listing
    // accepts choices without narrowing results and uses only this local page.
    final source = (await backend.load()).single.source;
    final genre = (await backend.filterChoices(source)).single;
    _check(genre.id == 'genre' && genre.options.contains('Fantasy'));
    await cachePage(
      '$_origin/popular?page=1',
      '<article class="book"><a class="link" href="/book/fixture"></a>'
          '<h2>Fixture listing</h2></article>',
    );
    final listing = await backend.browsePage(
      source,
      '',
      1,
      order: null,
      choices: {genre.id: 'Fantasy'},
      cancelled: () => false,
    );
    _check(!listing.hasNext && listing.books.single.title == 'Fixture listing');
    final unfiltered = await backend.browsePage(source, '', 1);
    _check(
      !unfiltered.hasNext && unfiltered.books.single == listing.books.single,
    );
    for (var i = 0; i < _chapters + 3; i++) {
      await cachePage(
        _chapter(i).toString(),
        '<html><body><div id="chapter-body"><p>Fixture page $i</p></div></body></html>',
      );
    }
    host.stage = _Stage.library;
    final ids = (
      active: await _link(0, _chapters),
      paused: await _link(_chapters, 1),
      cancelled: await _link(_chapters + 1, 1),
      completed: await _link(_chapters + 2, 1),
    );
    _check(await _selection() == ids);
    owned = ids;
    host.stage = _Stage.scheduling;
    await queue.setDelay(expected: await queue.delay(), milliseconds: 10000);
    _check(await queue.delay() == 10000);
    await queue.setDelay(expected: 10000, milliseconds: _defaultDelay);
    await _policy(true);
    await queue.add(ids.paused, [0]);
    await _notice(ids.paused, DownloadAction.pause);
    await queue.add(ids.cancelled, [0]);
    await _notice(ids.cancelled, DownloadAction.cancel);
    await queue.add(ids.completed, [0]);
    await queue.add(ids.active, List.generate(_chapters, (i) => i));
    final timer = Stopwatch()..start();
    await queue.work();
    host.stage = _Stage.checkpoint;
    var pacingChanged = false;
    while (timer.elapsed < const Duration(seconds: 95)) {
      final row = (await _progress(ids))!;
      final remaining = row.total - row.completed;
      _check(remaining >= 32);
      if (!pacingChanged && row.completed >= 3) {
        // The one-chapter book precedes the active job. Even excluding its
        // interval, a worker ignoring the configured pacing must not pass.
        _check(
          timer.elapsedMilliseconds >= (row.completed - 1) * _defaultDelay,
        );
        await queue.setDelay(
          expected: _defaultDelay,
          milliseconds: _restartDelay,
        );
        pacingChanged = true;
      }
      // Require a substantial persisted prefix as well as enough queued
      // chapters to cross the worker's 64-step continuation boundary.
      if (row.completed >= 24) {
        _check(remaining > 64);
        _check(await queue.delay() == _restartDelay);
        await _readCompleted(ids.completed);
        return remaining;
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    throw const FormatException();
  }

  Future<DownloadJob?> _progress(_Selection ids) async {
    final snapshot = await queue.load();
    final jobs = snapshot.jobs;
    _check(
      snapshot.verification == null &&
          jobs.every(
            (j) => j.failure == null && j.state != DownloadState.failed,
          ),
    );
    final paused = jobs.singleWhere((j) => j.bookId == ids.paused);
    _check(
      paused.state == DownloadState.paused &&
          paused.completed == 0 &&
          paused.total == 1,
    );
    if (jobs.length == 1) return null;
    final active = jobs.singleWhere((j) => j.bookId == ids.active);
    _check(active.total == _chapters && active.state == DownloadState.queued);
    if (jobs.length == 3 && host.phase == 'seed' && active.completed == 0) {
      final first = jobs.singleWhere((j) => j.bookId == ids.completed);
      _check(
        first.state == DownloadState.queued &&
            first.total == 1 &&
            first.completed == 0,
      );
    } else {
      _check(jobs.length == 2);
    }
    return active;
  }

  Future<void> _readCompleted(int id) async {
    _check((await library.read(id, 0)).text == 'Fixture page ${_chapters + 2}');
  }

  // Same persisted query as More > Downloads > Downloaded. Completed jobs
  // are absent from the active queue. A partial book may advance mid-query.
  Future<void> _downloaded(
    _Selection ids,
    int committed, {
    bool resumed = false,
  }) async {
    final saved = await library.queryShelf(
      ShelfView(filters: const {ShelfRule.downloaded: true}),
      search: '',
    );
    final expected = {ids.completed!, ids.active, if (resumed) ids.paused};
    _check(
      saved.ids.length == expected.length &&
          saved.ids.toSet().containsAll(expected) &&
          saved.items.length == expected.length,
    );
    for (final id in expected) {
      final book = saved.items.singleWhere((b) => b.id == id);
      final active = id == ids.active;
      final count = book.downloaded ?? 0;
      _check(
        book.sourceId == _source &&
            book.count == (active ? _chapters : 1) &&
            count >= (active ? committed : 1) &&
            count <= book.count,
      );
    }
    await _readCompleted(ids.completed!);
  }

  Future<int> _recover() async {
    host.stage = _Stage.reopen;
    final ids = await _selection();
    owned = ids;
    host.stage = _Stage.reopenQueue;
    final interval = await queue.delay();
    _check(interval == _restartDelay);
    final timer = Stopwatch()..start();
    final initial = await _progress(ids);
    host.stage = _Stage.reopenMissing;
    _check(initial != null);
    host.stage = _Stage.reopenBound;
    final committed = initial!.completed;
    final remaining = _chapters - committed;
    _check(committed > 0 && remaining > 0 && remaining <= host.maximum);
    host.stage = _Stage.reopenChapters;
    final chapters = await library.contents(ids.active);
    _check(
      chapters.length == _chapters &&
          chapters.where((c) => c.available).length >= committed,
    );
    await _downloaded(ids, committed);
    // No dispatch, resume or in-process fallback is allowed until every
    // previously accepted active chapter has committed after process death.
    // Allow a slow WorkManager reconnect and the continuation wake, within
    // the original hard limit. Never reset either budget on partial progress.
    final deadline = Duration(seconds: 55, milliseconds: remaining * interval);
    while (true) {
      host.stage = _Stage.reopenPoll;
      final active = await _progress(ids);
      if (active == null) break;
      host.stage = active.completed > committed
          ? _Stage.reopenPartial
          : _Stage.reopenIdle;
      _check(
        timer.elapsed < deadline && timer.elapsed < const Duration(seconds: 95),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    // The first item may already have been in flight during the reconnect.
    _check(timer.elapsedMilliseconds >= (remaining - 1) * interval);
    await _offline(ids);
    await _downloaded(ids, _chapters);
    _check(!(await library.contents(ids.paused)).single.available);
    host.stage = _Stage.resume;
    await _notice(ids.paused, DownloadAction.resume);
    _check(host.stage == _Stage.dispatch);
    final resumeTimer = Stopwatch()..start();
    host.stage = _Stage.resuming;
    while (true) {
      final jobs = (await queue.load()).jobs;
      if (jobs.isEmpty) break;
      final job = jobs.single;
      host.stage = switch (job.state) {
        DownloadState.paused => _Stage.paused,
        DownloadState.failed => _Stage.failed,
        DownloadState.queued => _Stage.resuming,
      };
      _check(
        job.bookId == ids.paused &&
            job.state == DownloadState.queued &&
            resumeTimer.elapsed < const Duration(seconds: 120),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    host.stage = _Stage.content;
    _check(
      (await library.read(ids.paused, 0)).text == 'Fixture page $_chapters',
    );
    _check(!(await library.contents(ids.cancelled)).single.available);
    await _downloaded(ids, _chapters, resumed: true);
    await _cleanup(ids);
    return remaining;
  }

  Future<void> _offline(_Selection ids) async {
    host.stage = _Stage.offline;
    for (var i = 0; i < _chapters; i++) {
      _check((await library.read(ids.active, i)).text == 'Fixture page $i');
    }
    _check(!(await library.contents(ids.cancelled)).single.available);
  }

  // The host can miss a reply while work continues, or the OS can defer
  // the entire launch. Only verify the existing synthetic selection.
  // Never authorize transfers or treat recovery as a restart measurement.
  Future<int> _finishInterrupted() async {
    host.stage = _Stage.finish;
    final ids = await _selection();
    final before = await library.libraryDiagnostics(checkIntegrity: true);
    final extra = ids.completed == null ? 0 : 1;
    _check(
      before.status == LibraryHealth.healthy &&
          before.counts?.books == 3 + extra &&
          before.counts?.chapters == _chapters + 2 + extra,
    );
    final chapters = await library.contents(ids.active);
    _check(chapters.length == _chapters);
    final jobs = (await queue.load()).jobs.toList();
    if (ids.completed case final id?) {
      if ((await library.contents(id)).single.available) {
        await _readCompleted(id);
      } else {
        _check(
          !(await platformSettingsStore.load()).backgroundSchedulingApproved,
        );
        final job = jobs.singleWhere((j) => j.bookId == id);
        _check(
          job.total == 1 &&
              job.completed == 0 &&
              (job.state == DownloadState.paused ||
                  job.state == DownloadState.failed),
        );
        jobs.remove(job);
      }
    }
    var completed = 0;
    for (final (index, chapter) in chapters.indexed) {
      if (chapter.available) {
        _check(
          (await library.read(ids.active, index)).text == 'Fixture page $index',
        );
        completed++;
      }
    }
    if (completed < _chapters) {
      _check(
        !(await platformSettingsStore.load()).backgroundSchedulingApproved,
      );
      final job = jobs.singleWhere((j) => j.bookId == ids.active);
      _check(
        job.total == _chapters &&
            job.completed == completed &&
            (job.state == DownloadState.paused ||
                job.state == DownloadState.failed),
      );
      jobs.remove(job);
    }
    _check(!(await library.contents(ids.cancelled)).single.available);
    if ((await library.contents(ids.paused)).single.available) {
      _check(jobs.isEmpty);
      _check(
        (await library.read(ids.paused, 0)).text == 'Fixture page $_chapters',
      );
    } else {
      final job = jobs.single;
      _check(
        job.bookId == ids.paused &&
            job.total == 1 &&
            job.completed == 0 &&
            (job.state == DownloadState.paused ||
                job.state == DownloadState.failed),
      );
    }
    await _cleanup(ids);
    return 0;
  }

  Future<void> _cleanup(_Selection ids) async {
    host.stage = _Stage.cleanup;
    // Revalidate the exact source, links and marker before removing only
    // this launch's synthetic records. Failures preserve the profile.
    _check(await _selection() == ids);
    if ((await platformSettingsStore.load()).backgroundSchedulingApproved) {
      await _policy(false);
    }
    if (ids.completed != null) {
      await queue.setDelay(
        expected: await queue.delay(),
        milliseconds: _defaultDelay,
      );
    }
    owned = null;
    for (final id in [ids.active, ids.paused, ids.cancelled, ?ids.completed]) {
      await library.remove(id);
    }
    await backend.uninstall(_source);
    await _empty();
    await library.releaseIdleConnections();
    await marker.writeAsString(_ready, flush: true);
  }
}
