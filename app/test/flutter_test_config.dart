import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/features/speech/speech_services.dart';
import 'package:nextreader/features/tracking/tracking.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/data/translation_service.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'speech/speech_fixture.dart';
import 'tracking/tracking_fixture.dart';
import 'translation/test_settings_store.dart';
import 'translation/translation_fixture.dart';

/// Widget tests have no platform storage channel. Keep preferences isolated
/// from installed copies of the application. Device tests use real storage.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  enableTestStores();
  // Large catalogs use a background isolate in AssetBundle.loadString. Fake
  // widget clocks cannot await it. Decode the same real bytes in this isolate.
  AppStrings.testCatalogLoader = (key) async {
    final data = await rootBundle.load(key);
    return utf8.decode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  };
  testReadingSettings = TestSettingsStore();
  testAudioStudioStore = SpeechProfileFixture();
  testSpeechProbe = SpeechProbeFixture.new;
  testTrackingService = TrackingFixture();
  testTranslationService = TranslationFixture();
  SharedPreferences.setMockInitialValues({});
  await testMain();
}
