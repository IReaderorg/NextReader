import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/presentation/covered_art.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'session_case.dart' show TestVault, TestVerifier;

void main() {
  testWidgets(
    'cover privacy applies to shared book artwork and resets after changing the book or leaving the app',
    (tester) async {
      final store = TestVault()..saved = const PrivacyProfile(hideCovers: true);
      final controller = SecurityController(
        AppLock(store, TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => false,
        supportsDevice: () async => false,
      );
      addTearDown(controller.dispose);
      await controller.load();
      Future<void> show(int id) async {
        await tester.pumpWidget(
          SecurityScope(
            controller: controller,
            child: MaterialApp(
              locale: const Locale('es'),
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: Center(
                child: BookArtwork(
                  seed: id,
                  identity: id,
                  width: 140,
                  load: () async => base64Decode(
                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(1);
      expect(find.byType(CoveredArt), findsOneWidget);
      expect(find.bySemanticsLabel('Mostrar portada'), findsOneWidget);
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      await tester.tap(find.byType(CoveredArt));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Mostrar portada'), findsNothing);
      expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
      await show(2);
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      await tester.tap(find.byType(CoveredArt));
      controller.background();
      controller.resume();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    },
  );
}
