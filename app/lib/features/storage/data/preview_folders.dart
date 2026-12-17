import 'package:shared_preferences/shared_preferences.dart';

import '../domain/destination.dart';

/// Browser preview data is transient. No persistent folder grants are offered.
BackupDestination? createStorage(SharedPreferences preferences) => null;
