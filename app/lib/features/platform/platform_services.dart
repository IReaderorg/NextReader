import 'data/multi_window_io.dart'
    if (dart.library.js_interop) 'data/multi_window_web.dart';
import 'data/platform_services_impl.dart';
import 'domain/platform_settings.dart';

export 'domain/deep_links.dart';
export 'domain/platform_settings.dart';

final PlatformSettingsStore platformSettingsStore =
    SharedPreferencesPlatformSettingsStore();
final PlatformDeepLinkChannel deepLinkChannel = PlatformDeepLinkChannel();
final PlatformNotificationBridge platformNotificationBridge =
    const PlatformNotificationBridge();
final MultiWindowOpener multiWindowOpener = createMultiWindowOpener();
