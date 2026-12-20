// Separate benchmark entry point. It never starts the normal application,
// opens a library, reads preferences, or requests a source or account.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart'
    show
        FlutterError,
        defaultTargetPlatform,
        kIsWeb,
        kProfileMode,
        kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_viewport.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/reader/display.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'chrome.dart';
import 'fixtures.dart';
import 'libraries.dart';
import 'sampler.dart';

const _work = Workload();

void main() {
  const nonce = String.fromEnvironment('NEXTREADER_PROBE_ID');
  final report = RenderReport(allowedNonce(nonce) ? nonce : 'local');
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    final phone = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    if (!_work.valid || (phone && (kReleaseMode || !allowedNonce(nonce)))) {
      report.write('failed', {'code': 'configuration'});
      return;
    }
    FlutterError.onError = (_) => report.write('failed', {'code': 'framework'});
    runApp(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        theme: ReaderDesign.theme(Palette.paper, Brightness.light),
        debugShowCheckedModeBanner: false,
        home: _Journey(report),
      ),
    );
  }, (_, _) => report.write('failed', {'code': 'workload'}));
}

enum _Scene { preparing, shelf, chapters, complete }

// Android can send a duplicate metrics notification during startup. Compare
// the actual layout and display inputs, including insets and text scaling.
final class ProbeViewport {
  ProbeViewport.capture(FlutterView view)
    : _metrics = MediaQueryData.fromView(view),
      _hz = view.display.refreshRate;

  final MediaQueryData _metrics;
  final double _hz;

  bool matches(FlutterView view) =>
      _metrics == MediaQueryData.fromView(view) &&
      _hz == view.display.refreshRate;
}

class _Journey extends StatefulWidget {
  const _Journey(this.report);
  final RenderReport report;
  @override
  State<_Journey> createState() => _JourneyState();
}

class _JourneyState extends State<_Journey> with WidgetsBindingObserver {
  final settings = ReadingPreferences(null);
  final reader = ScrollController(keepScrollOffset: false);
  final source = PreviewLibrary(empty: true);
  final rowKeys = List.generate(3, (_) => GlobalKey());
  final binding = WidgetsBinding.instance;
  late final sampler = FrameSampler(_work, widget.report);
  late final RenderShelf shelf;
  late final Book book;
  late final List<ChapterInfo> rows;
  ScrollPosition? shelfPosition;
  MaterialPageRoute<void>? route;
  Future<void>? opening;
  int selected = 0;
  bool active = false;
  late FlutterView measuredView;
  late ProbeViewport viewport;
  _Scene scene = _Scene.preparing;

  @override
  void initState() {
    super.initState();
    binding.addObserver(this);
    binding.addPostFrameCallback((_) => unawaited(_exercise()));
  }

  @override
  void dispose() {
    active = false;
    sampler.dispose();
    binding.removeObserver(this);
    reader.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (active && !viewport.matches(measuredView)) {
      widget.report.write('failed', {'code': 'viewportChanged'});
    }
  }

  @override
  void didChangeTextScaleFactor() => didChangeMetrics();

  @override
  void didChangeAccessibilityFeatures() => didChangeMetrics();

  @override
  void didChangePlatformBrightness() => didChangeMetrics();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (active && state != AppLifecycleState.resumed) {
      widget.report.write('failed', {'code': 'backgrounded'});
    }
  }

  void _check() {
    if (!mounted || widget.report.closed) throw StateError('stopped');
  }

  Future<void> _exercise() async {
    // A window can be created before the OS gives it focus. Count no part
    // of this startup handshake as a UI sample. Never measure unfocused work.
    final startup = Stopwatch()..start();
    do {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    } while (mounted &&
        binding.lifecycleState != AppLifecycleState.resumed &&
        startup.elapsed < const Duration(seconds: 12));
    if (!mounted) return;
    _check();
    if (binding.lifecycleState != AppLifecycleState.resumed) {
      widget.report.write('failed', {'code': 'notVisible'});
      return;
    }
    final view = View.of(context);
    final reportedHz = view.display.refreshRate;
    final text = prose(_work.paragraphs);
    final query = searchFixture();
    shelf = RenderShelf(_work.books);
    book = await source.saveBook('A winter crossing', 'River', [
      for (var i = 1; i <= rowKeys.length; i++)
        (title: 'Passage $i', text: '$i\n$text'),
    ]);
    rows = await source.contents(book.id);
    if (!mounted) return;
    _check();
    widget.report.write('start', {
      'mode': kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug',
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
      'displayHz': reportedHz.isFinite && reportedHz > 0 ? reportedHz : null,
      'widthPx': view.physicalSize.width.round(),
      'heightPx': view.physicalSize.height.round(),
      'pixelRatio': view.devicePixelRatio,
      'textScale': MediaQuery.textScalerOf(context).scale(16) / 16,
      'workload': {
        ..._work.json,
        if (_work.chrome) ...{
          'disableAnimations': MediaQuery.disableAnimationsOf(context) ? 1 : 0,
          'highContrast': MediaQuery.highContrastOf(context) ? 1 : 0,
        },
      },
      'textUnits': text.length,
      'ticksPerSecond': _work.ticks == 0 ? null : _work.ticks,
    });
    measuredView = view;
    viewport = ProbeViewport.capture(view);
    final phone = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    try {
      if (phone && !await DisplayRequest.keepScreenOn(true)) {
        widget.report.write('failed', {'code': 'notVisible'});
        return;
      }
      _check();
      if (binding.lifecycleState != AppLifecycleState.resumed ||
          !viewport.matches(measuredView)) {
        widget.report.write('failed', {'code': 'notVisible'});
        return;
      }
      active = true;
      sampler.start();
      for (var i = 0; i < _work.repeats; i++) {
        _check();
        if (route != null) await _back();
        await sampler.measure('previewQuery', i, () async {
          final result = await search(query);
          if (result.ids.length != 6 || result.ids.first != 509) {
            throw StateError('bad search result');
          }
        });
        await _shelf(i);
        await _chapter(i);
        await _scroll('readerScroll', i, reader.position, distance: 2400);
      }

      _check();
      await sampler.measure(
        'idle',
        0,
        () => Future<void>.delayed(Duration(seconds: _work.idleSeconds)),
        repeated: false,
      );
      var remaining = _work.sessionSeconds;
      for (var i = 0; remaining > 0; i++) {
        _check();
        if (i > 0 && i % 3 == 0) {
          await _back();
          await _chapter(i, repeated: false);
        }
        final seconds = math.min(10, remaining);
        await _scroll(
          'sessionScroll',
          i,
          reader.position,
          distance: seconds * 800.0,
          duration: Duration(seconds: seconds),
          repeated: false,
        );
        remaining -= seconds;
      }
      _check();
      active = false;
      await _back();
      _check();
      setState(() => scene = _Scene.complete);
      widget.report.write('complete', {'warmWall': sampler.summary()});
    } finally {
      active = false;
      sampler.dispose();
      if (phone) await DisplayRequest.keepScreenOn(false);
    }
  }

  Future<void> _shelf(int run) async {
    final queries = shelf.queries, pages = shelf.pages;
    shelfPosition = null;
    await sampler.measure(
      'shelfOpen',
      run,
      () async {
        setState(() => scene = _Scene.shelf);
        // A real LibraryShelf schedules its query after mounting. Wait for
        // its scrollable, not an arbitrary time or a loading indicator.
        for (var i = 0; i < 30 && shelfPosition == null; i++) {
          await binding.endOfFrame;
          _check();
        }
        if (shelfPosition == null ||
            shelf.lastCount != _work.books ||
            shelf.queries == queries) {
          throw StateError('shelf missing');
        }
      },
      details: () => {
        'queries': shelf.queries - queries,
        'books': shelf.lastCount,
      },
    );
    await _scroll(
      'shelfScroll',
      run,
      shelfPosition!,
      distance: 9600,
      extra: () => {
        'pageRequests': shelf.pages - pages,
        'largestFetch': shelf.largestFetch,
      },
    );
  }

  Future<void> _scroll(
    String phase,
    int run,
    ScrollPosition position, {
    required double distance,
    Duration? duration,
    bool repeated = true,
    Map<String, num> Function()? extra,
  }) async {
    _check();
    final start = position.pixels;
    final end = position.maxScrollExtent;
    final target = start >= end - 1
        ? math.max(0.0, start - distance)
        : math.min(end, start + distance);
    if ((start - target).abs() < 1) throw StateError('empty viewport');
    await sampler.measure(
      phase,
      run,
      () async {
        await position.animateTo(
          target,
          duration: duration ?? Duration(milliseconds: _work.scrollMs),
          curve: Curves.linear,
        );
        if ((position.pixels - target).abs() > 1) {
          throw StateError('scroll interrupted');
        }
      },
      continuous: true,
      repeated: repeated,
      details: () => {
        'distanceDp': (position.pixels - start).abs().round(),
        'viewportDp': position.viewportDimension.round(),
        ...?extra?.call(),
      },
    );
  }

  Future<void> _chapter(int run, {bool repeated = true}) async {
    _check();
    selected = run % rows.length;
    setState(() => scene = _Scene.chapters);
    await binding.endOfFrame;
    _check();
    final row = rowKeys[selected].currentWidget! as ChapterRow;
    opening = null;
    await sampler.measure(
      repeated
          ? (_work.chrome ? 'chapterEnter' : 'chapterFirstFrame')
          : 'sessionChapter',
      run,
      () async {
        row.open!();
        await opening!;
        // Include all entrance frames before the sampler waits for callbacks.
        if (_work.chrome) await _waitForRoute();
      },
      repeated: repeated,
    );
    if (!_work.chrome) await _waitForRoute();
  }

  Future<void> _waitForRoute() async {
    final animation = route!.animation!;
    while (animation.status != AnimationStatus.completed) {
      _check();
      if (animation.status == AnimationStatus.dismissed) {
        throw StateError('route interrupted');
      }
      await binding.endOfFrame;
    }
  }

  Future<void> _open(int index) async {
    final chapter = await source.read(book.id, index);
    if (!mounted) return;
    _check();
    final next = MaterialPageRoute<void>(
      builder: (_) {
        final content = ReaderChapter(
          title: chapter.title,
          index: index,
          count: rows.length,
          active: true,
          settings: settings,
          onAction: (_) => _unexpected(),
          child: ChapterBody(text: chapter.text),
        );
        return ReadingScope(
          preferences: settings,
          child: _work.chrome
              ? RenderReader(
                  title: book.title,
                  scroll: reader,
                  chapter: content,
                )
              : Scaffold(
                  body: SafeArea(
                    child: IgnorePointer(
                      child: ReaderPaper(
                        settings: settings,
                        child: SingleChildScrollView(
                          controller: reader,
                          padding: EdgeInsets.symmetric(
                            horizontal: settings.sideMargin,
                            vertical: settings.verticalMargin,
                          ),
                          child: content,
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
    );
    route = next;
    unawaited(Navigator.of(context).push<void>(next));
    await binding.endOfFrame;
    if (!reader.hasClients ||
        !reader.position.hasContentDimensions ||
        reader.position.maxScrollExtent <= 0) {
      throw StateError('missing chapter');
    }
  }

  Future<void> _back() async {
    _check();
    final previous = route!;
    Navigator.of(context).pop();
    await previous.completed;
    route = null;
    opening = null;
  }

  Never _unexpected() => throw StateError('unexpected interaction');

  bool get _showPill => _work.chrome && scene == _Scene.shelf;

  @override
  Widget build(BuildContext context) => Scaffold(
    extendBody: _showPill,
    bottomNavigationBar: _showPill ? renderNavigation() : null,
    body: SafeArea(
      bottom: !_showPill,
      child: ExcludeFocus(
        child: IgnorePointer(
          child: switch (scene) {
            _Scene.preparing => const SizedBox.expand(),
            _Scene.complete => Center(child: Text(context.l10n.done)),
            _Scene.shelf => PageStorage(
              bucket: PageStorageBucket(),
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (event) {
                  if (event.metrics.axis == Axis.vertical &&
                      event.metrics.maxScrollExtent > 0 &&
                      event.context
                              .findAncestorWidgetOfExactType<BookViewport>() !=
                          null) {
                    shelfPosition ??= Scrollable.maybeOf(event.context)
                        ?.position;
                  }
                  return false;
                },
                child: LibraryShelf(
                  library: shelf,
                  settings: settings,
                  open: (_, _) async => _unexpected(),
                  onImport: _unexpected,
                  onSources: _unexpected,
                  onRefresh: () async => _unexpected(),
                ),
              ),
            ),
            _Scene.chapters => ListView(
              children: [
                for (final row in rows.indexed)
                  ChapterRow(
                    key: rowKeys[row.$1],
                    index: row.$1,
                    info: row.$2,
                    current: row.$1 == selected,
                    mapped: false,
                    selected: false,
                    selecting: false,
                    numbersOnly: false,
                    open: () {
                      opening = _open(row.$1);
                    },
                    select: null,
                    transfer: null,
                  ),
              ],
            ),
          },
        ),
      ),
    ),
  );
}
