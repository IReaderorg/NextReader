import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/onboarding/domain/onboarding.dart';

import 'setup_repository.dart';

void main() {
  test(
    'cancel or deny never completes setup and app-only is always available',
    () async {
      final repository = SetupRepository();
      final flow = Onboarding(repository);
      expect(flow.step, SetupStep.welcome);
      expect(await flow.finish(), isFalse);
      flow.start();
      expect(await flow.chooseFolder(), isFalse);
      expect(flow.step, SetupStep.storage);
      repository.denied = true;
      await expectLater(flow.chooseFolder(), throwsStateError);
      expect(flow.busy, isFalse);
      expect(flow.step, SetupStep.storage);
      expect(repository.completed, isEmpty);
      await flow.useAppStorage();
      expect(repository.privateChoices, 1);
      expect(flow.step, SetupStep.privacy);
      expect(await flow.finish(), isTrue);
      expect(repository.completed, [(sync: false, share: false)]);
      expect(await flow.finish(), isFalse);
    },
  );

  test(
    'stale taps cannot launch two pickers, and Back can change the choice',
    () async {
      final repository = SetupRepository()..label = 'My books';
      final flow = Onboarding(repository)..start();
      final pending = flow.chooseFolder();
      flow.back();
      expect(flow.step, SetupStep.storage);
      expect(await flow.chooseFolder(), isFalse);
      expect(await pending, isTrue);
      expect(repository.pickers, 1);
      expect(flow.folder, 'My books');
      flow.back();
      expect(flow.step, SetupStep.storage);
      repository.label = null;
      expect(await flow.chooseFolder(), isFalse);
      flow.keepFolder();
      expect(flow.step, SetupStep.privacy);
      expect(flow.folder, 'My books');
      flow.back();
      await flow.useAppStorage();
      expect(flow.folder, isNull);
      expect(flow.step, SetupStep.privacy);
    },
  );

  test(
    'services require configuration and explicit consent at commit time',
    () async {
      final repository = SetupRepository()
        ..canShareTranslations = true
        ..canSync = true;
      final flow = Onboarding(repository)..start();
      await flow.useAppStorage();
      expect(flow.cloudSync, isFalse);
      expect(flow.shareTranslations, isFalse);
      flow.cloudSync = true;
      flow.shareTranslations = true;
      repository.canShareTranslations = false;
      repository.failSave = true;
      await expectLater(flow.finish(), throwsStateError);
      expect(flow.busy, isFalse);
      repository.failSave = false;
      expect(await flow.finish(), isTrue);
      expect(repository.completed, [(sync: true, share: false)]);
    },
  );
}
