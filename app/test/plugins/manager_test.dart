import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/plugins/domain/plugins.dart';
import 'package:nextreader/features/plugins/plugin_scope.dart';
import 'package:nextreader/features/plugins/presentation/plugins_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

const _url = 'https://repo.example.org/index.min.json';

PluginOffer _offer(int version) => PluginOffer(
  id: 'test.theme',
  name: 'Summer fog',
  description: 'A muted palette',
  version: version,
  author: 'Fixture',
  kind: PluginKind.theme,
  size: 512,
  sha256: 'a' * 64,
);

class _Store implements PluginStore {
  int downloads = 0, requests = 0;
  bool stale = false;
  final bytes = Uint8List.fromList([1, 2]);
  PluginLibrary current = (revision: 0, installed: []);

  @override
  Future<PluginLibrary> load() async => current;

  @override
  Future<List<String>> repositories() async => [_url];

  @override
  Future<List<PluginOffer>> catalog(String url) async {
    expect(url, _url);
    requests++;
    return [_offer(2)];
  }

  @override
  Future<Uint8List?> pick() async => bytes;

  @override
  Future<PluginPackage> inspect(Uint8List bytes) async =>
      PluginPackage(info: _offer(1), enabled: true, selectionKey: 'key');

  @override
  Future<PluginLibrary> importFile(
    Uint8List bytes,
    String sha256,
    int revision,
  ) async {
    expect(bytes, same(this.bytes));
    expect(sha256, _offer(1).sha256);
    expect(revision, current.revision);
    return current = (
      revision: revision + 1,
      installed: [await inspect(bytes)],
    );
  }

  @override
  Future<PluginLibrary> install(
    String url,
    PluginOffer offer,
    int revision,
  ) async {
    expect(url, _url);
    expect(offer.sha256, _offer(2).sha256);
    expect(revision, current.revision);
    downloads++;
    if (stale) throw const PluginFailure(PluginIssue.stale);
    return current = (
      revision: revision + 1,
      installed: [
        PluginPackage(
          info: offer,
          enabled: true,
          selectionKey: 'remote',
          repositoryUrl: url,
        ),
      ],
    );
  }

  @override
  Future<PluginLibrary> upgrade(
    String url,
    List<String> digests,
    int revision,
  ) async {
    expect(digests, [_offer(2).sha256]);
    return install(url, _offer(2), revision);
  }

  @override
  Future<PluginLibrary> change(
    String id,
    PluginAction action,
    int revision,
  ) async {
    expect(revision, current.revision);
    expect(id, current.installed.single.info.id);
    return current = (
      revision: revision + 1,
      installed: [
        if (action != PluginAction.remove)
          PluginPackage(
            info: _offer(1),
            selectionKey: 'key',
            enabled: action == PluginAction.enable,
          ),
      ],
    );
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<PluginController> _open(
  WidgetTester tester,
  _Store store, {
  String language = 'en',
}) async {
  final controller = PluginController(store);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      home: PluginsPage(controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  expect(store.requests, 0);
  return controller;
}

void main() {
  testWidgets(
    'a local file requires review and can be disabled or removed offline',
    (tester) async {
      final store = _Store();
      final controller = await _open(tester, store);
      await _tap(tester, find.text('Install from file'));
      expect(find.text('Summer fog'), findsOneWidget);
      expect(controller.enabled, isEmpty);
      await _tap(tester, find.text('Cancel'));
      expect(store.current.revision, 0);
      await _tap(tester, find.text('Install from file'));
      await _tap(tester, find.text('Install'));
      expect(controller.enabled.single.version, 1);
      final old = store.current;
      await _tap(tester, find.byType(Switch));
      expect(controller.enabled, isEmpty);
      controller.accept(old);
      expect(controller.enabled, isEmpty);
      await _tap(tester, find.text('Summer fog'));
      await _tap(tester, find.text('Uninstall'));
      await _tap(tester, find.text('Cancel'));
      expect(store.current.installed, isNotEmpty);
      await _tap(tester, find.text('Summer fog'));
      await _tap(tester, find.text('Uninstall'));
      await _tap(tester, find.text('Uninstall'));
      expect(store.current.installed, isEmpty);
      expect(store.requests, 0);
    },
  );

  testWidgets(
    'browsing a saved repository needs an explicit download and checks stale approvals',
    (tester) async {
      final store = _Store()..stale = true;
      final controller = await _open(tester, store);
      await _tap(tester, find.text('Browse repository'));
      expect(store.requests, 0);
      await _tap(tester, find.text('Review repository'));
      expect(store.requests, 1);
      await _tap(tester, find.text('Summer fog'));
      expect(store.downloads, 0);
      await _tap(tester, find.text('Install'));
      expect(store.downloads, 1);
      expect(controller.enabled, isEmpty);
      expect(
        find.text('The plugin changed. Reload and review it again.'),
        findsOneWidget,
      );
      store.stale = false;
      await _tap(tester, find.text('Summer fog'));
      await _tap(tester, find.text('Install'));
      expect(controller.enabled.single.version, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'repository updates require review and keep the original version on cancel',
    (tester) async {
      final store = _Store()
        ..current = (
          revision: 1,
          installed: [
            PluginPackage(
              info: _offer(1),
              enabled: true,
              selectionKey: 'remote',
              repositoryUrl: _url,
            ),
          ],
        );
      final controller = await _open(tester, store);
      await _tap(tester, find.text('Summer fog'));
      await _tap(tester, find.text('Check for Updates'));
      expect(store.requests, 1);
      await _tap(tester, find.byTooltip('Update All'));
      await _tap(tester, find.text('Cancel'));
      expect(store.downloads, 0);
      expect(controller.enabled.single.version, 1);
      await _tap(tester, find.byTooltip('Update All'));
      await _tap(tester, find.text('Update All'));
      expect(store.downloads, 1);
      expect(controller.enabled.single.version, 2);
    },
  );

  testWidgets('installed themes stay readable on a narrow RTL device', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _Store();
    await store.importFile(store.bytes, _offer(1).sha256, 0);
    await _open(tester, store, language: 'fa');
    expect(find.text('افزونه‌ها'), findsOneWidget);
    await _tap(tester, find.text('Summer fog'));
    expect(find.text('A muted palette'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
