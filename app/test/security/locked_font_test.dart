import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/features/storage/data/device_setup.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_case.dart' show TestVault, TestVerifier;

final class _Fonts implements ReaderFontRepository {
  final opening = Completer<void>();
  final bytes = Completer<void>();
  int starts = 0, reads = 0, registrations = 0;

  @override
  Future<void> activate(ReaderFont font, {bool Function()? current}) async {
    starts++;
    await opening.future;
    if (current?.call() == false) return;
    reads++;
    await bytes.future;
    if (current?.call() == false) return;
    registrations++;
  }

  @override
  Future<ReaderFont?> importFont() async => fail('unexpected picker');
  @override
  Future<void> collect(ReaderFont? selected) async => fail('unexpected change');
}

final class _AppOnly implements FolderDriver {
  @override
  bool get supported => false;
  @override
  Future<FolderGrant?> pick() async => fail('unexpected picker');
  @override
  Future<void> release(String id) async => fail('unexpected release');
  @override
  Future<void> write(
    String id,
    String name,
    BackupArchive archive, {
    bool Function()? stillApproved,
  }) async => fail('unexpected export');
}

Future<SharedPreferences> _saved() {
  SharedPreferences.setMockInitialValues({
    'readerFont.v1': jsonEncode({
      'digest': '3' * 64,
      'name': 'Saved family',
      'size': 42,
    }),
  });
  return SharedPreferences.getInstance();
}

Future<SecurityController> _locked(WidgetTester tester, _Fonts files) async {
  final vault = TestVault();
  final setup = AppLock(vault, TestVerifier());
  await setup.open();
  await setup.setSecret(SecretKind.pin, '7241');
  final security = SecurityController(
    AppLock(vault, TestVerifier()),
    protect: (_) async => true,
    authenticate: (_) async => false,
    supportsDevice: () async => false,
  );
  addTearDown(security.dispose);
  await tester.pumpWidget(
    NextReader(
      library: PreviewLibrary(),
      preferences: await _saved(),
      fontRepository: files,
      security: security,
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Unlock'), findsOneWidget);
  return security;
}

Future<void> _unlock(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), '7241');
  await tester.tap(find.text('Unlock'));
  await tester.pumpAndSettle();
}

ReaderFont? _active(WidgetTester tester) => tester
    .widget<ReadingScope>(find.byType(ReadingScope))
    .notifier!
    .fonts
    ?.active;

void main() {
  testWidgets('a saved font waits for unlock and skips a stale database open', (
    tester,
  ) async {
    final files = _Fonts()..bytes.complete();
    final owner = await _locked(tester, files);
    expect(files.starts, 0);
    await _unlock(tester);
    expect(files.starts, 1);
    owner.lockNow();
    files.opening.complete();
    await tester.pumpAndSettle();
    expect(files.reads, 0);
    expect(_active(tester), isNull);
    await _unlock(tester);
    expect(files.reads, 1);
    expect(_active(tester)?.name, 'Saved family');
    owner.lockNow();
    await tester.pumpAndSettle();
    await _unlock(tester);
    expect(files.reads, 1);
  });

  testWidgets('a late font from an earlier unlock cannot become active', (
    tester,
  ) async {
    final files = _Fonts()..opening.complete();
    final owner = await _locked(tester, files);
    await _unlock(tester);
    expect(files.reads, 1);
    owner.lockNow();
    await tester.pumpAndSettle();
    await _unlock(tester);
    files.bytes.complete();
    await tester.pumpAndSettle();
    expect(files.reads, 2);
    expect(files.registrations, 1);
    expect(_active(tester)?.name, 'Saved family');
  });

  testWidgets('an unavailable face retains its choice without repeated reads', (
    tester,
  ) async {
    final files = _Fonts()..opening.complete();
    final owner = await _locked(tester, files);
    await _unlock(tester);
    files.bytes.completeError(const ReaderFontFailure());
    await tester.pumpAndSettle();
    final settings = tester
        .widget<ReadingScope>(find.byType(ReadingScope))
        .notifier!;
    expect(settings.fonts?.active, isNull);
    expect(settings.fonts?.selected?.name, 'Saved family');
    expect(settings.fonts?.busy, isFalse);
    owner.lockNow();
    await tester.pumpAndSettle();
    await _unlock(tester);
    expect(files.reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a discarded home never registers a pending font', (
    tester,
  ) async {
    final files = _Fonts()..opening.complete();
    await _locked(tester, files);
    await _unlock(tester);
    expect(files.reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    files.bytes.complete();
    await tester.pumpAndSettle();
    expect(files.registrations, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'offline setup waits for explicit completion before restoring the font',
    (tester) async {
      final files = _Fonts()
        ..opening.complete()
        ..bytes.complete();
      final store = await _saved();
      final storage = DeviceSetup(store, _AppOnly());
      await tester.pumpWidget(
        NextReader(
          library: PreviewLibrary(),
          preferences: store,
          storage: storage,
          fontRepository: files,
        ),
      );
      await tester.pumpAndSettle();
      for (final label in ['Get Started', 'Continue', 'Complete Setup']) {
        final item = find.text(label);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        expect(files.starts, 0);
        await tester.tap(item);
        await tester.pumpAndSettle();
      }
      expect(storage.completed, isTrue);
      expect(storage.cloudSync, isFalse);
      expect(files.starts, 1);
      expect(_active(tester)?.name, 'Saved family');
    },
  );
}
