import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/video/presentation/mx_player_overlay.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _wide = [
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];
const _tall = ['DeviceOrientation.portraitUp'];
const _automatic = <String>[];

class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

void _backgroundAndResume(WidgetTester tester) {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

List<List<String>> _record(WidgetTester tester, {Completer<void>? first}) {
  final requests = <List<String>>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemChrome.setPreferredOrientations') {
      requests.add(List<String>.from(call.arguments as List));
      if (requests.length == 1) await first?.future;
    }
    return null;
  });
  tester.view.devicePixelRatio = 1;
  tester.view.display.size = const Size(412, 860);
  tester.view.physicalSize = const Size(412, 860);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    tester.view.resetPhysicalSize();
    tester.view.display.resetSize();
    tester.view.resetDevicePixelRatio();
  });
  return requests;
}

Widget _player(
  ReadingPreferences prefs,
  VideoControls controls, {
  bool audioOnly = false,
  bool onStage = true,
}) => ReadingScope(
  preferences: prefs,
  child: MaterialApp(
    home: Scaffold(
      body: TickerMode(
        enabled: onStage,
        child: MxVideoPlayerShell(
          controls: controls,
          surface: const TextField(),
          title: 'Film',
          audioOnly: audioOnly,
        ),
      ),
    ),
  ),
);

void main() {
  final mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'desktop and web playback leave orientation to the system',
    (tester) async {
      final requests = _record(tester);
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(ReadingPreferences(null), controls));
      expect(find.byTooltip('Switch to portrait'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests, isEmpty);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      if (kIsWeb) ...[TargetPlatform.android, TargetPlatform.iOS],
    }),
  );
  if (kIsWeb) return;

  testWidgets(
    'rotation keeps the surface mounted and remembers the choice across videos',
    (tester) async {
      final requests = _record(tester);
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store, restoreFont: false);
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(prefs, controls));
      expect(requests, [_wide]);
      final decoder = tester.state(find.byType(TextField));
      tester.view.physicalSize = const Size(860, 412);
      await tester.pump();
      await tester.tap(find.byTooltip('Switch to portrait'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(requests, [_wide, _tall]);
      expect(find.byTooltip('Switch to landscape'), findsOneWidget);
      expect(tester.state(find.byType(TextField)), same(decoder));
      final target = tester.getSize(find.byTooltip('Switch to landscape'));
      expect(target.shortestSide, greaterThanOrEqualTo(48));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests, [_wide, _tall, _automatic]);
      await store.reload();
      final reopened = ReadingPreferences(store, restoreFont: false);
      await tester.pumpWidget(_player(reopened, controls));
      expect(requests.last, _tall);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests.last, _automatic);
    },
    variant: mobile,
  );

  testWidgets(
    'a delayed platform reply cannot replay a disposed or audio-only player',
    (tester) async {
      final first = Completer<void>();
      final requests = _record(tester, first: first);
      final prefs = ReadingPreferences(null);
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(prefs, controls, audioOnly: true));
      expect(requests, isEmpty);
      expect(find.byTooltip('Switch to portrait'), findsNothing);
      await tester.pumpWidget(_player(prefs, controls));
      await tester.tap(find.byTooltip('Switch to portrait'));
      await tester.pump();
      await tester.pumpWidget(_player(prefs, controls, audioOnly: true));
      expect(find.byTooltip('Switch to landscape'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      first.complete();
      await tester.pump();
      expect(requests, [_wide, _automatic]);
    },
    variant: mobile,
  );

  testWidgets(
    'covered video yields orientation and private rotation stays in this player',
    (tester) async {
      final requests = _record(tester);
      final prefs = ReadingPreferences(null)..incognito = true;
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(prefs, controls));
      await tester.tap(find.byTooltip('Switch to portrait'));
      await tester.pump();
      expect(prefs.videoLandscape, isTrue);
      await tester.pumpWidget(_player(prefs, controls, onStage: false));
      _backgroundAndResume(tester);
      await tester.pump();
      expect(requests, [_wide, _tall, _automatic]);
      await tester.pumpWidget(_player(prefs, controls));
      expect(requests.last, _tall);
      _backgroundAndResume(tester);
      await tester.pump();
      expect(requests, [_wide, _tall, _automatic, _tall, _tall]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_player(prefs, controls));
      expect(requests.last, _wide);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('a private turn belongs to the current decoder session', (
    tester,
  ) async {
    final requests = _record(tester);
    final first = VideoControls();
    final replacement = VideoControls();
    addTearDown(first.dispose);
    addTearDown(replacement.dispose);
    final prefs = ReadingPreferences(null)..incognito = true;
    await tester.pumpWidget(_player(prefs, first));
    await tester.tap(find.byTooltip('Switch to portrait'));
    await tester.pump();
    await tester.pumpWidget(_player(prefs, replacement));
    expect(requests, [_wide, _tall, _wide]);
    expect(prefs.videoLandscape, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(requests.last, _automatic);
  }, variant: mobile);

  testWidgets(
    'overlapping player routes do not reset a newer orientation on disposal',
    (tester) async {
      final requests = _record(tester);
      final a = VideoControls();
      final b = VideoControls();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final prefs = ReadingPreferences(null)..incognito = true;
      Widget routes({required bool both}) => ReadingScope(
        preferences: prefs,
        child: MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                if (both)
                  MxVideoPlayerShell(
                    key: const ValueKey('older'),
                    controls: a,
                    surface: const SizedBox.expand(),
                    title: 'Older',
                  ),
                MxVideoPlayerShell(
                  key: const ValueKey('newer'),
                  controls: b,
                  surface: const SizedBox.expand(),
                  title: 'Newer',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(routes(both: true));
      await tester.tap(find.byTooltip('Switch to portrait').last);
      await tester.pump();
      await tester.pumpWidget(routes(both: false));
      expect(requests, [_wide, _tall]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests, [_wide, _tall, _automatic]);
    },
    variant: mobile,
  );

  testWidgets(
    'large displays return to the system policy even in a narrow window',
    (tester) async {
      final requests = _record(tester);
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(ReadingPreferences(null), controls));
      tester.view.display.size = const Size(1280, 800);
      await tester.pump();
      expect(requests, [_wide, _automatic]);
      expect(find.byTooltip('Switch to portrait'), findsNothing);
      tester.view.display.size = const Size(412, 860);
      await tester.pump();
      expect(requests, [_wide, _automatic, _wide]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'failed preference writes leave a usable rotation control and prior choice',
    (tester) async {
      _record(tester);
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesStorePlatform.instance = _FailingStore();
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final prefs = ReadingPreferences(
        await SharedPreferences.getInstance(),
        restoreFont: false,
      );
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(_player(prefs, controls));
      await tester.tap(find.byTooltip('Switch to portrait'));
      await tester.pump();
      expect(prefs.videoLandscape, isTrue);
      expect(prefs.savingVideoLandscape, isFalse);
      expect(find.byTooltip('Switch to portrait'), findsOneWidget);
      expect(
        find.text('Could not save the video orientation. Try again.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );
}
