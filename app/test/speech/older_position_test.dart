import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/playback.dart';
import 'package:nextreader/features/speech/domain/playback_controls.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'narration_identity_test.dart' show repeatedBook;
import 'playback_test.dart' show TestSpeech;

class _Older extends TestSpeech implements OlderListeningPositions {
  _Older() : super(stream: Stream.value(const SpeechState(hasPosition: true)));

  int probes = 0, checks = 0;
  bool present = true;
  OlderListeningPosition? result = (offset: 8, ambiguous: true);

  @override
  Future<bool> hasPreviousPosition(Narration chapter) async {
    probes++;
    return present;
  }

  @override
  Future<OlderListeningPosition?> previousPosition(Narration chapter) async {
    checks++;
    return result;
  }
}

Future<void> _drawer(
  WidgetTester tester,
  _Older player, {
  bool remember = true,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final book = repeatedBook(remember: remember);
  await tester.pumpWidget(
    MaterialApp(
      locale: AppStrings.localeFor('es'),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      localeListResolutionCallback: AppStrings.resolve,
      home: SpeechSheet(chapter: book.opened, book: book, repository: player),
    ),
  );
  await tester.pumpAndSettle();
  expect(player.probes, 0);
  tester.state<ScaffoldState>(find.byType(Scaffold)).openEndDrawer();
  await tester.pumpAndSettle();
  expect(player.checks, 0);
}

void main() {
  test('an exact prior point moves only the idle cursor until Play', () async {
    final player = _Older()..result = (offset: 8, ambiguous: false);
    final controls = PlaybackControls(
      opened: repeatedBook().opened,
      repository: player,
    );
    addTearDown(controls.detach);
    controls.update(const SpeechState(hasPosition: true));
    await controls.recoverPosition(() async => fail('unambiguous'));
    expect(controls.cursor, 8);
    expect(player.starts, 0);
    expect(player.seeks, isEmpty);
    await controls.toggle();
    expect(player.lastOffset, 8);
    expect(player.checks, 1);
  });

  test('a position invalidated during confirmation cannot be used', () async {
    final player = _Older();
    final controls = PlaybackControls(
      opened: repeatedBook().opened,
      repository: player,
    );
    addTearDown(controls.detach);
    controls.update(const SpeechState(hasPosition: true));
    await expectLater(
      controls.recoverPosition(() async {
        player.result = null;
        return true;
      }),
      throwsA(PlaybackFailure.stale),
    );
    expect(controls.cursor, 0);
    expect(player.starts, 0);
    expect(player.seeks, isEmpty);
  });

  test('a resumed player cannot be moved by an old confirmation', () async {
    final player = _Older();
    final chapter = repeatedBook().opened;
    final controls = PlaybackControls(opened: chapter, repository: player);
    addTearDown(controls.detach);
    controls.update(const SpeechState(hasPosition: true));
    await expectLater(
      controls.recoverPosition(() async {
        controls.update(
          SpeechState(
            phase: SpeechPhase.paused,
            chapterId: chapter.id,
            hasPosition: true,
            offset: 2,
          ),
        );
        return true;
      }),
      throwsA(PlaybackFailure.stale),
    );
    expect(controls.cursor, 2);
    expect(player.checks, 1);
    expect(player.seeks, isEmpty);
  });

  for (final accept in [false, true]) {
    testWidgets('Spanish recovery requires a deliberate choice ($accept)', (
      tester,
    ) async {
      final player = _Older();
      await _drawer(tester, player);
      final action = find.text('Recuperar posición anterior');
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('¿Usar la posición en este capítulo?'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(player.starts, 0);
      if (accept) {
        await tester.tap(find.text('Usar posición'));
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(player.seeks, isEmpty);
      expect(player.starts, 0);
      expect(player.checks, accept ? 2 : 1);
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pumpAndSettle();
      expect(player.starts, 1);
      expect(player.lastOffset, accept ? 8 : null);
    });
  }

  testWidgets('a different chapter cannot claim a point', (tester) async {
    final player = _Older()..result = null;
    await _drawer(tester, player);
    final action = find.text('Recuperar posición anterior');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.textContaining('No se encontró una posición'), findsOneWidget);
    expect(player.starts, 0);
    expect(player.seeks, isEmpty);
  });

  for (final private in [false, true]) {
    testWidgets('no old point or private session hides recovery ($private)', (
      tester,
    ) async {
      final player = _Older()..present = false;
      await _drawer(tester, player, remember: !private);
      expect(find.text('Recuperar posición anterior'), findsNothing);
      expect(player.probes, private ? 0 : 1);
    });
  }
}
