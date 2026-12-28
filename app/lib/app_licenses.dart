import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _registered = false;

/// Read notices only when Flutter opens the licenses page.
void registerAssetLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    final notices = {
      'omnira_engine': ['licenses/native/Rust.txt'],
      'hls.js 1.7.5': ['licenses/hls.js/LICENSE.txt'],
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...{
        'AndroidX': ['licenses/native/Android.txt'],
        'Google ML Kit & Play services': ['licenses/native/Google.txt'],
      },
      'IReader': ['licenses/ireader/NOTICE.txt', 'l10n/LICENSE.txt'],
      'IReader translations': ['l10n/NOTICE.txt', 'l10n/LICENSE.txt'],
      'Iris UI Kit': ['licenses/iris/NOTICE.txt', 'licenses/iris/LICENSE.txt'],
      'Roboto': ['fonts/roboto_license.txt'],
      'Lora': ['fonts/OFL.txt'],
      'Noto Naskh Arabic': ['fonts/NotoNaskhArabic-OFL.txt'],
      'Omnira UI': [
        'fonts/NOTICE.txt',
        'fonts/Bengali-OFL.txt',
        'fonts/Devanagari-OFL.txt',
        'fonts/Malayalam-OFL.txt',
        'fonts/Tamil-OFL.txt',
        'fonts/Sinhala-OFL.txt',
        'fonts/Thai-OFL.txt',
        'fonts/CJK-OFL.txt',
      ],
    };
    for (final entry in notices.entries) {
      final parts = await Future.wait(
        entry.value.map(
          (path) => rootBundle.loadString('assets/$path', cache: false),
        ),
      );
      yield LicenseEntryWithLineBreaks([entry.key], parts.join('\n'));
    }
  });
}
