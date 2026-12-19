import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/security/data/privacy_store.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/presentation/privacy_gate.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';

import 'session_case.dart' show TestVault;

class _Vault implements SecureVault {
  final cause = StateError('private-vault-path private-credential');
  bool unreadable = true;

  @override
  Future<String?> read(String key) async {
    if (unreadable) throw cause;
    return '{"verifier":"private-verifier"';
  }

  @override
  Future<void> replace(String key, String? value) async => throw cause;
}

class _Verifier implements LocalVerifier {
  Object? failure;

  @override
  Future<bool> check(String secret, String verifier) async {
    if (failure case final error?) throw error;
    return secret == '7112';
  }

  @override
  Future<String> create(String secret) async => 'private-verifier';
}

Widget _app(SecurityController owner, String language) => MaterialApp(
  locale: Locale(language),
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  builder: (context, child) => PrivacyGate(controller: owner, child: child!),
  home: const Scaffold(body: Text('opened')),
);

SecurityController _controller(
  TestVault vault,
  _Verifier verifier,
  Duration Function() clock,
) => SecurityController(
  AppLock(vault, verifier, clock: clock),
  protect: (_) async => true,
  supportsDevice: () async => false,
  authenticate: (_) async => false,
);

void main() {
  test(
    'vault errors keep the operation and malformed records hide the input',
    () async {
      final vault = _Vault();
      final store = PrivacyStore(vault);
      Matcher failure(LockOperation operation) => throwsA(
        isA<LockFailure>()
            .having((error) => error.operation, 'operation', operation)
            .having((error) => error.cause, 'cause', same(vault.cause))
            .having(
              (error) => error.toString(),
              'summary',
              isNot(contains('private-')),
            ),
      );
      await expectLater(store.load(), failure(LockOperation.readVault));
      await expectLater(
        store.save(const PrivacyProfile()),
        failure(LockOperation.writeVault),
      );
      vault.unreadable = false;
      await expectLater(
        store.load(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.toString(),
            'summary',
            isNot(contains('private-')),
          ),
        ),
      );
    },
  );
  test(
    'private verifier errors keep their operation and leave the lock sealed',
    () async {
      final cause = StateError('private-verifier private-credential');
      final verifier = _Verifier()..failure = cause;
      final vault = TestVault()
        ..saved = const PrivacyProfile(
          credential: (kind: SecretKind.pin, verifier: 'private-verifier'),
        );
      final session = AppLock(vault, verifier);
      await session.open();
      await expectLater(
        session.unlock('7112'),
        throwsA(
          isA<LockFailure>()
              .having(
                (error) => error.operation,
                'operation',
                LockOperation.verify,
              )
              .having((error) => error.issue, 'issue', LockIssue.verify)
              .having((error) => error.cause, 'cause', same(cause))
              .having(
                (error) => error.toString(),
                'summary',
                isNot(contains('private-')),
              ),
        ),
      );
      expect(session.locked, isTrue);
      expect(session.retryIn, Duration.zero);
    },
  );
  testWidgets('a failed vault stays sealed and can be retried in Spanish', (
    tester,
  ) async {
    final vault = TestVault()..fail = true;
    final owner = _controller(vault, _Verifier(), () => Duration.zero);
    addTearDown(owner.dispose);
    await tester.pumpWidget(_app(owner, 'es'));
    await tester.pumpAndSettle();
    expect(owner.sealed, isTrue);
    expect(find.text('opened'), findsNothing);
    expect(find.textContaining('vault offline'), findsNothing);
    expect(find.textContaining('Desbloquea el dispositivo'), findsOneWidget);
    vault.fail = false;
    final retry = tester.element(find.byType(PrivacyGate)).l10n.retry;
    await tester.tap(find.text(retry));
    await tester.pumpAndSettle();
    expect(find.text('opened'), findsOneWidget);
  });

  testWidgets('verifier failures and retry limits follow the active locale', (
    tester,
  ) async {
    final verifier = _Verifier()
      ..failure = StateError(
        'private-verifier /private-path?secret=private-token',
      );
    final vault = TestVault()
      ..saved = const PrivacyProfile(
        credential: (kind: SecretKind.pin, verifier: 'private-verifier'),
      );
    var elapsed = Duration.zero;
    final owner = _controller(vault, verifier, () => elapsed);
    addTearDown(owner.dispose);
    await tester.pumpWidget(_app(owner, 'es'));
    await tester.pumpAndSettle();
    Future<void> unlock(String value) async {
      await tester.enterText(find.byType(TextField), value);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-'), findsNothing);
    }

    await unlock('7112');
    expect(owner.sealed, isTrue);
    expect(find.textContaining('No se pudieron verificar'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await tester.pumpWidget(_app(owner, 'ar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تعذّر التحقق'), findsOneWidget);
    expect(find.textContaining('No se pudieron verificar'), findsNothing);

    verifier.failure = null;
    await tester.pumpWidget(_app(owner, 'es'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await unlock('0000');
    }
    expect(find.text('Vuelve a intentarlo en 5 segundos.'), findsOneWidget);
    elapsed = const Duration(milliseconds: 4300);
    await unlock('7112');
    expect(find.text('Vuelve a intentarlo en 1 segundo.'), findsOneWidget);
    expect(owner.sealed, isTrue);
    elapsed = const Duration(seconds: 5);
    await unlock('7112');
    expect(find.text('opened'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
