import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/bridge/http/http_api.dart' show RpcFailure;
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/data/source_errors.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/sources/domain/use_cases.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/features/sources/presentation/source_install_controls.dart';
import 'package:omnira/features/sources/presentation/source_recovery.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

const _private =
    'source.id_mismatch https://fixture.example.test/private-path?token=private-key';

class _Catalog extends TestCatalog {
  int detailsRequests = 0;

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    if (++detailsRequests == 1) {
      throw sourceAdapterFailure(
        SourceOperation.catalog,
        const RpcFailure(_private),
      );
    }
    return current;
  }

  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => throw sourceAdapterFailure(SourceOperation.browse, _private);
}

void main() {
  test(
    'server resolution preserves safe reasons without showing raw errors',
    () {
      final absent = playbackAdapterFailure(const RpcFailure('source.removed'));
      final empty = playbackAdapterFailure('source.unavailable');
      expect(absent.sourceIssue, SourceIssue.removed);
      expect(empty.sourceIssue, SourceIssue.contentUnavailable);
      expect(
        playbackAdapterFailure('source.network').sourceIssue,
        SourceIssue.network,
      );
      expect(
        playbackAdapterFailure('source.permission').issue,
        PlaybackIssue.permission,
      );
      expect(playbackAdapterFailure(absent), same(absent));
      final untrusted = playbackAdapterFailure('source.removed $_private');
      expect(untrusted.sourceIssue, isNull);
      expect(untrusted.toString(), 'video.unavailable');
    },
  );

  testWidgets(
    'verification never assumes a browser handoff or replays search',
    (tester) async {
      // A site visit is only valid while its originating screen is foreground.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final registry = SourceRegistry(Store());
      final restricted = Source(
        id: 'restricted',
        name: 'Restricted',
        base: Uri.parse('https://site.example.org/private-path'),
        language: 'en',
        version: 1,
        origins: const ['https://api.example.org'],
      );
      await registry.install([testSource, restricted], null);
      final issue = sourceAdapterFailure(
        SourceOperation.browse,
        const RpcFailure('source.verification'),
      ).issue;
      expect(issue, SourceIssue.verificationRequired);

      Future<void> showRecovery(Source source, SourceIssue failure) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Scaffold(
              body: SourceRecovery(
                issue: failure,
                source: source,
                registry: registry,
                retry: () => fail('unexpected retry'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await showRecovery(restricted, issue);
      final s = tester.element(find.byType(SourceRecovery)).l10n;
      expect(find.text(s.sourceHealthVerify), findsOneWidget);
      expect(find.text(s.sourcePreferenceAccessUnavailable), findsOneWidget);
      expect(find.text(s.sourceOpenSite), findsNothing);
      expect(find.textContaining('private-path'), findsNothing);
      expect(find.text(s.tryAgain), findsNothing);

      await showRecovery(testSource, SourceIssue.nativeVerification);
      expect(find.text(s.safeVerifyNative), findsOneWidget);
      expect(find.text(s.sourceOpenSite), findsNothing);
      expect(find.text(s.tryAgain), findsNothing);

      await showRecovery(testSource, issue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.tryAgain), findsNothing);
      await tester.tap(find.text(s.sourceOpenSite));
      // The native browser can stay open indefinitely while the user acts.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining(testSource.base.origin), findsOneWidget);
      expect(find.textContaining(s.networkBrowser), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining(testSource.base.origin), findsNothing);
      expect(find.byType(SourceRecovery), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  test('book preview errors map once across native and HTTP without leaking page data', () {
    final codes = {
      'page.permission': SourceIssue.pageUnavailable,
      'page.unsupported': SourceIssue.pageUnavailable,
      'page.invalid': SourceIssue.catalogInvalid,
      'page.network': SourceIssue.network,
      'page.limit': SourceIssue.catalogLimit,
      'page.stale': SourceIssue.changed,
      'refresh.stale': SourceIssue.changed,
      'refresh.storage': SourceIssue.catalogLibrary,
      'page.stale $_private': SourceIssue.unavailable,
    };
    for (final entry in codes.entries) {
      for (final cause in [entry.key, RpcFailure(entry.key)]) {
        final failure = sourceAdapterFailure(SourceOperation.catalog, cause);
        expect(failure.issue, entry.value);
        expect(failure.cause, same(cause));
        expect(failure.toString(), isNot(contains('private-')));
      }
    }
  });

  test('diagnostics only recognize the exact public source ID error', () {
    for (final cause in <Object>[
      'diagnostics.invalidSource',
      const RpcFailure('diagnostics.invalidSource'),
    ]) {
      final result = sourceAdapterFailure(SourceOperation.diagnostics, cause);
      expect(result.issue, SourceIssue.invalidSource);
      expect(result.operation, SourceOperation.diagnostics);
      expect(result.cause, same(cause));
      expect(
        sourceAdapterFailure(SourceOperation.read, cause).issue,
        SourceIssue.unavailable,
      );
    }
    final other = sourceAdapterFailure(
      SourceOperation.diagnostics,
      'diagnostics.invalidSource $_private',
    );
    expect(other.issue, SourceIssue.unavailable);
    expect(other.toString(), isNot(contains('private')));
  });

  test(
    'FFI and RPC failures retain operation and cause without echoing them',
    () {
      for (final cause in <Object>[
        _private,
        const RpcFailure(_private),
        StateError(_private),
      ]) {
        final failure = sourceAdapterFailure(SourceOperation.read, cause);
        expect(failure.operation, SourceOperation.read);
        expect(failure.cause, same(cause));
        expect(failure.issue, SourceIssue.unavailable);
        expect(failure.toString(), isNot(contains('private-')));
        expect(SourceInstallIssue.from(failure), SourceInstallIssue.package);
      }
      for (final cause in <Object>[
        'source.id_mismatch',
        const RpcFailure('source.metadata_mismatch'),
      ]) {
        final failure = sourceAdapterFailure(SourceOperation.install, cause);
        expect(SourceInstallIssue.from(failure), SourceInstallIssue.mismatch);
        expect(failure.operation, SourceOperation.install);
        expect(
          sourceAdapterFailure(SourceOperation.read, failure),
          same(failure),
        );
      }
    },
  );

  test('search keeps a safe typed reason without the adapter cause', () async {
    final results = await FindBooks(_Catalog())([testSource], 'book', 1);
    expect(results.errors.single.issue, SourceIssue.unavailable);
    expect(results.errors.single.name, testSource.name);
    expect(results.errors.toString(), isNot(contains('private-')));
  });

  testWidgets('Spanish details recover after a private RPC failure', (
    tester,
  ) async {
    final catalog = _Catalog();
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final service = SourceLibrary(
      PreviewLibrary(empty: true),
      registry,
      catalog,
      QueueProbe(),
    );
    addTearDown(service.dispose);
    await tester.pumpWidget(
      DownloadScope(
        downloads: service,
        child: MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DetailsPage(
            match: (source: testSource, book: catalog.book),
            onSave: (_, _, _, {existing}) async => fail('unexpected save'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final labels = tester.element(find.byType(DetailsPage)).l10n;
    expect(find.textContaining('private-'), findsNothing);
    expect(find.textContaining('source.id_mismatch'), findsNothing);
    expect(find.textContaining('Comprueba la fuente'), findsOneWidget);
    await tester.tap(find.text(labels.tryAgain));
    await tester.pumpAndSettle();
    expect(catalog.detailsRequests, 2);
    expect(find.byIcon(Icons.library_add_outlined), findsOneWidget);
    expect(find.text(labels.addToLibrary), findsOneWidget);
    expect(find.byTooltip(labels.bookFavorite), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
