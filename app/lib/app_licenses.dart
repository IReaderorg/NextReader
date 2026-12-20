import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _registered = false;

/// Read notices only when Flutter opens the licenses page.
void registerAssetLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    const notices = {
      'IReader': ['licenses/ireader/NOTICE.txt', 'l10n/LICENSE.txt'],
      'IReader translations': ['l10n/NOTICE.txt', 'l10n/LICENSE.txt'],
      'Iris UI Kit': ['licenses/iris/NOTICE.txt', 'licenses/iris/LICENSE.txt'],
      'Roboto': ['fonts/roboto_license.txt'],
      'Lora': ['fonts/OFL.txt'],
      'Noto Naskh Arabic': ['fonts/NotoNaskhArabic-OFL.txt'],
    };
    for (final entry in notices.entries) {
      final parts = await Future.wait(
        entry.value.map((path) => rootBundle.loadString('assets/$path')),
      );
      yield LicenseEntryWithLineBreaks([entry.key], parts.join('\n'));
    }
  });
}
