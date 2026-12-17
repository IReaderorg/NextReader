import 'dart:typed_data';

import '../../domain/source.dart';
import 'script_files.dart';

ScriptFiles createScriptFiles() => _UnsupportedFiles();

Future<Uint8List> downloadScriptCover(Source source, Uri url) =>
    Future.error(const SourceFailure('Script artwork requires a native host.'));

final class _UnsupportedFiles implements ScriptFiles {
  Future<T> _unsupported<T>() => Future.error(
    const SourceFailure(
      'Use NextReader on Android or Windows to manage extension files.',
    ),
  );

  @override
  Future<Uint8List> fetch(Uri url) => _unsupported();
  @override
  Future<void> save(ScriptIdentity identity, Uint8List bytes) => _unsupported();
  @override
  Future<String> readScript(Source source) => _unsupported();
  @override
  Future<void> collect(Set<String> keep) => _unsupported();
}
