import '../../domain/install_script.dart';
import 'stub.dart' if (dart.library.io) 'native.dart' as platform;

export 'verification.dart' show scriptDigest;

/// Fetch for review, then publish only explicitly approved bytes.
/// No method executes code. A read never initiates a download.
abstract interface class ScriptFiles implements ScriptRepository {
  factory ScriptFiles() => platform.createScriptFiles();
}
