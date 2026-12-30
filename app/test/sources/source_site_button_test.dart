import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/source_recovery.dart';
import 'package:omnira/features/sources/presentation/source_site.dart';

import '../downloads/source_library_test.dart' show Store;
import '../l10n/feature_locale.dart';
import 'fixtures.dart';

class _Visits extends Store implements SourceSiteAccess {
  final result = Completer<SiteVisit>();
  int opens = 0;
  bool cancelled = false;

  @override
  Future<SiteVisit> visitSite(
    Source source, {
    required bool recoverSession,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) async {
    expect(current(), isTrue);
    opens++;
    final watch = changes.listen((_) {
      if (!current()) cancelled = true;
    });
    try {
      return await result.future;
    } finally {
      // This broadcast subscription detaches synchronously. The visit result
      // must not wait for a cleanup future outside the widget test clock.
      unawaited(watch.cancel());
    }
  }
}

Widget _site(SourceRegistry registry, VoidCallback retry) => localizedFeature(
  Scaffold(
    body: SourceSiteButton(
      registry: registry,
      source: testSource,
      retry: retry,
    ),
  ),
);

Future<void> _mountSite(
  WidgetTester tester,
  SourceRegistry registry,
  VoidCallback retry,
) async {
  await tester.pumpWidget(_site(registry, retry));
  // The localized home route loads before the visit can be started.
  await tester.pumpAndSettle();
}

void main() {
  for (final result in [SiteVisit.completed, SiteVisit.cancelled]) {
    testWidgets('unchanged recovery survives a rebuild and respects $result', (
      tester,
    ) async {
      final visits = _Visits();
      final registry = SourceRegistry(visits);
      await registry.install([testSource], null);
      var retries = 0;
      void retry() => retries++;
      Widget recovery() => localizedFeature(
        Scaffold(
          body: SourceRecovery(
            issue: SourceIssue.verificationRequired,
            registry: registry,
            source: testSource,
            retry: retry,
          ),
        ),
        language: 'es',
      );
      await tester.pumpWidget(recovery());
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.public_rounded));
      await tester.pump();
      await tester.pumpWidget(recovery());
      expect(visits.cancelled, isFalse);
      visits.result.complete(result);
      await tester.pumpAndSettle();
      expect(visits.opens, 1);
      expect(retries, result == SiteVisit.completed ? 1 : 0);
    });
  }

  testWidgets('a pending visit cannot retry a replacement request', (
    tester,
  ) async {
    final visits = _Visits();
    final registry = SourceRegistry(visits);
    await registry.install([testSource], null);
    final retries = <String>[];
    await _mountSite(tester, registry, () => retries.add('first'));
    await tester.tap(find.byIcon(Icons.public_rounded));
    await tester.pump();
    await tester.pumpWidget(_site(registry, () => retries.add('second')));
    expect(visits.cancelled, isTrue);
    visits.result.complete(SiteVisit.completed);
    await tester.pumpAndSettle();
    expect(retries, isEmpty);
    expect(find.byIcon(Icons.public_rounded), findsOneWidget);
  });

  testWidgets('returning from another route cannot revive a visit', (
    tester,
  ) async {
    final visits = _Visits();
    final registry = SourceRegistry(visits);
    await registry.install([testSource], null);
    var retries = 0;
    await _mountSite(tester, registry, () => retries++);
    final nav = Navigator.of(tester.element(find.byType(SourceSiteButton)));
    await tester.tap(find.byIcon(Icons.public_rounded));
    await tester.pump();
    final other = nav.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold()),
    );
    await tester.pump();
    expect(visits.cancelled, isTrue);
    nav.pop();
    await other;
    visits.result.complete(SiteVisit.completed);
    await tester.pumpAndSettle();
    expect(retries, 0);
  });

  testWidgets('reinstalling the same source retires the original visit', (
    tester,
  ) async {
    final visits = _Visits();
    final registry = SourceRegistry(visits);
    await registry.install([testSource], null);
    var retries = 0;
    await _mountSite(tester, registry, () => retries++);
    await tester.tap(find.byIcon(Icons.public_rounded));
    await tester.pump();
    await registry.install([testSource], null);
    await tester.pump();
    expect(visits.cancelled, isTrue);
    visits.result.complete(SiteVisit.completed);
    await tester.pumpAndSettle();
    expect(retries, 0);
  });

  testWidgets('only one Continue retries the same installation', (
    tester,
  ) async {
    final visits = _Visits();
    final registry = SourceRegistry(visits);
    await registry.install([testSource], null);
    var retries = 0;
    void retry() => retries++;
    await _mountSite(tester, registry, retry);
    await tester.tap(find.byIcon(Icons.public_rounded));
    await tester.tap(find.byIcon(Icons.public_rounded));
    await tester.pumpWidget(_site(registry, retry));
    expect(visits.opens, 1);
    visits.result.complete(SiteVisit.completed);
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(visits.cancelled, isFalse);
  });

  testWidgets(
    'the globe is available for a website but never a private library key',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      Future<void> show(String path) async {
        await tester.pumpWidget(
          localizedFeature(
            Scaffold(
              body: SourceSiteButton(
                registry: registry,
                source: testSource,
                page: testSource.base.resolve(path),
              ),
            ),
            language: 'es',
          ),
        );
        await tester.pumpAndSettle();
      }

      await show('/work/3');
      expect(find.byIcon(Icons.public_rounded), findsOneWidget);
      await show('/.omnira/illustrated/v1/read/m/3/episode/8');
      expect(find.byIcon(Icons.public_rounded), findsNothing);
      await show('/work/3?lang=es');
      expect(find.byIcon(Icons.public_rounded), findsOneWidget);
    },
  );
}
