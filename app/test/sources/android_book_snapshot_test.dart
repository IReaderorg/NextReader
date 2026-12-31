import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/sources/domain/public_book_page.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/android_book_snapshot.dart';
import 'package:omnira/features/sources/presentation/book_web_view.dart';

const _type = 'dev.omnira.app/book_snapshot';
const _channel = MethodChannel('$_type/7');
const _details = BookPageAction.details;
const _chapters = BookPageAction.chapters;
const _review = (
  receipt: 'approval',
  publicationStatus: null,
  title: 'Book',
  author: 'Writer',
  chapterCount: 4,
);
final _target = (
  bookId: 7,
  revision: 3,
  sourceId: 'sample',
  bookUrl: Uri.parse('https://books.invalid/book'),
);
final _denied = throwsA(isA<SourceFailure>());

class _Port implements PublicBookPagePort {
  List<String> paragraphs = const [];
  Uint8List display = Uint8List.fromList('<p>Book</p>'.codeUnits);
  final calls = <String>[];
  Completer<void>? opening;
  Completer<void>? preparing;
  Completer<void>? applying;
  Completer<bool>? checking;
  bool visible = true;
  bool painted = true;

  @override
  Future<PublicBookPage> open(BookPageTarget target) async {
    expect(target, _target);
    calls.add('open');
    await opening?.future;
    return (
      sessionId: 'session',
      pageId: 'page',
      origin: 'https://books.invalid',
      actions: {_details, _chapters},
      display: display,
      paragraphs: paragraphs,
    );
  }

  @override
  Future<BookPageReview> prepare(
    String sessionId,
    String pageId,
    BookPageAction action,
  ) async {
    calls.add('prepare $sessionId $pageId ${action.name}');
    await preparing?.future;
    return _review;
  }

  @override
  Future<void> apply(
    String sessionId,
    String pageId,
    BookPageAction action,
    String receipt,
  ) async {
    calls.add('apply $sessionId $pageId ${action.name} $receipt');
    await applying?.future;
  }

  @override
  Future<void> discard(String sessionId, String receipt) async =>
      calls.add('discard $sessionId $receipt');

  @override
  Future<void> close(String sessionId) async => calls.add('close $sessionId');

  Future<Object?> platform(MethodCall call) async {
    calls.add(call.method);
    if (call.method == 'show') {
      expect(call.arguments, isA<Uint8List>());
      expect(call.arguments, display);
      return painted;
    }
    expect(call.arguments, isNull);
    if (call.method == 'current' && checking != null) return checking!.future;
    return call.method == 'current' && visible;
  }
}

Future<BookWebView> _attach(WidgetTester tester, _Port port) async {
  final web = await androidBookSnapshot(port)(_target);
  addTearDown(web.dispose);
  expect(web, isA<BookSnapshotView>());
  expect(web.value.actions, isEmpty);
  expect(web.value.pageId, isNull);
  await expectLater(web.prepare(_details, 'page'), _denied);
  await tester.pumpWidget(const SizedBox());
  final view = web.build(tester.element(find.byType(SizedBox))) as AndroidView;
  expect(view.viewType, _type);
  expect(view.creationParams, isNull);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _channel,
    port.platform,
  );
  view.onPlatformViewCreated!(7);
  await tester.pump();
  return web;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets('unsupported platforms cannot start an external request', (
    tester,
  ) async {
    final port = _Port();
    await expectLater(androidBookSnapshot(port)(_target), _denied);
    expect(port.calls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('only bounded display bytes can cross the platform boundary', (
    tester,
  ) async {
    for (final size in [0, 2 * 1024 * 1024 + 1]) {
      final port = _Port()..display = Uint8List(size);
      await expectLater(androidBookSnapshot(port)(_target), _denied);
      expect(port.calls, ['open', 'close session']);
    }
    final mixed = _Port()..paragraphs = const ['Unexpected second rendering'];
    await expectLater(androidBookSnapshot(mixed)(_target), _denied);
    expect(mixed.calls, ['open', 'close session']);
  });

  testWidgets(
    'a painted preview authorizes one matching receipt after visible checks',
    (tester) async {
      final port = _Port();
      final web = await _attach(tester, port);
      expect(web.value.pageId, 'page');
      expect(web.value.actions, {_details, _chapters});
      expect(port.calls, ['open', 'show']);
      await expectLater(web.navigate(BookWebCommand.reload), _denied);
      await expectLater(web.prepare(_details, 'another'), _denied);
      expect(await web.prepare(_details, 'page'), _review);
      await expectLater(web.prepare(_chapters, 'page'), _denied);
      await expectLater(web.apply(_details, 'other', 'approval'), _denied);
      await expectLater(web.apply(_details, 'page', 'other'), _denied);
      await expectLater(web.apply(_chapters, 'page', 'approval'), _denied);
      await web.apply(_details, 'page', 'approval');
      await expectLater(web.apply(_details, 'page', 'approval'), _denied);
      await web.discard('approval');
      web.dispose();
      expect(port.calls, [
        'open',
        'show',
        'current',
        'prepare session page details',
        'current',
        'current',
        'apply session page details approval',
        'release',
        'close session',
      ]);
    },
  );

  testWidgets(
    'cancel and loss of visibility revoke a proposal without a write',
    (tester) async {
      final port = _Port();
      final web = await _attach(tester, port);
      await web.prepare(_chapters, 'page');
      await web.discard('foreign');
      await web.discard('approval');
      await web.discard('approval');
      await expectLater(web.apply(_chapters, 'page', 'approval'), _denied);
      await web.prepare(_details, 'page');
      port.visible = false;
      await expectLater(web.apply(_details, 'page', 'approval'), _denied);
      expect(web.value.pageId, isNull);
      expect(port.calls.where((name) => name.startsWith('discard')), [
        'discard session approval',
      ]);
      expect(port.calls.where((name) => name.startsWith('apply')), isEmpty);
      expect(port.calls.last, 'close session');
    },
  );

  testWidgets(
    'a failed surface never enables actions or leaves a session open',
    (tester) async {
      final port = _Port()..painted = false;
      final web = await _attach(tester, port);
      expect(web.value.actions, isEmpty);
      expect(web.value.pageId, isNull);
      await expectLater(web.prepare(_details, 'page'), _denied);
      expect(port.calls, ['open', 'show', 'release', 'close session']);
    },
  );

  testWidgets(
    'detached during open revokes late responses even after resuming',
    (tester) async {
      final port = _Port()..opening = Completer<void>();
      final denied = expectLater(androidBookSnapshot(port)(_target), _denied);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      port.opening!.complete();
      await denied;
      expect(port.calls, ['open', 'close session']);
    },
  );

  testWidgets(
    'detached during preparation retires one session and its late approval',
    (tester) async {
      final port = _Port()..preparing = Completer<void>();
      final web = await _attach(tester, port);
      final denied = expectLater(web.prepare(_details, 'page'), _denied);
      await tester.pump();
      await expectLater(web.prepare(_details, 'page'), _denied);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      port.preparing!.complete();
      await denied;
      await expectLater(web.apply(_details, 'page', 'approval'), _denied);
      expect(port.calls, [
        'open',
        'show',
        'current',
        'prepare session page details',
        'release',
        'close session',
      ]);
    },
  );

  testWidgets('a lost apply response discards its unconfirmed receipt once', (
    tester,
  ) async {
    final port = _Port()..applying = Completer<void>();
    final web = await _attach(tester, port);
    await web.prepare(_details, 'page');
    final denied = expectLater(
      web.apply(_details, 'page', 'approval'),
      _denied,
    );
    await tester.pump();
    port.applying!.completeError(const SourceFailure(SourceIssue.unavailable));
    await denied;
    await web.discard('approval');
    await expectLater(web.apply(_details, 'page', 'approval'), _denied);
    expect(port.calls.where((name) => name.startsWith('discard')), [
      'discard session approval',
    ]);
  });

  testWidgets(
    'native revocation wins over a late visible response during apply',
    (tester) async {
      final port = _Port();
      final web = await _attach(tester, port);
      await web.prepare(_chapters, 'page');
      port.checking = Completer<bool>();
      final denied = expectLater(
        web.apply(_chapters, 'page', 'approval'),
        _denied,
      );
      await tester.pump();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(const MethodCall('invalid')),
        null,
      );
      port.checking!.complete(true);
      await denied;
      expect(web.value.actions, isEmpty);
      expect(port.calls.where((name) => name.startsWith('apply')), isEmpty);
      expect(port.calls.last, 'close session');
    },
  );

  testWidgets('a commit that really succeeded survives disposal once', (
    tester,
  ) async {
    final port = _Port()..applying = Completer<void>();
    final web = await _attach(tester, port);
    await web.prepare(_details, 'page');
    final pending = web.apply(_details, 'page', 'approval');
    await tester.pump();
    await expectLater(web.apply(_details, 'page', 'approval'), _denied);
    web.dispose();
    port.applying!.complete();
    await pending;
    expect(port.calls.where((name) => name.startsWith('apply')).length, 1);
    expect(port.calls.last, 'close session');
  });
}
