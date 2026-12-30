import 'data/app_installer_stub.dart'
    if (dart.library.io) 'data/app_installer_io.dart';
import 'data/app_updates.dart';
import 'domain/app_updates.dart';

export 'domain/app_updates.dart';

const AppUpdates appUpdates = EngineAppUpdates();
const AppInstaller appInstaller = PlatformAppInstaller();
