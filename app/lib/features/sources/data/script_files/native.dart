import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../../../shared/data/managed_blobs.dart';
import '../../domain/source.dart';
import 'download.dart';
import 'script_files.dart' show ScriptFiles;
import 'verification.dart';

export 'download.dart' show ScriptPage;

ScriptFiles createScriptFiles() =>
    NativeScriptFiles(support: getApplicationSupportDirectory);

const _storageFailure = SourceFailure(
  'Cannot access the private extension cache.',
);

/// Review-only downloads never look up the application support directory.
final class NativeScriptFiles implements ScriptFiles {
  NativeScriptFiles({
    required Future<Directory> Function() support,
    this._visit = visitScriptPage,
  }) : _files = ManagedBlobs<SourceFailure>(
         support: support,
         directory: 'source-scripts-v1',
         suffix: 'nrs',
         label: 'script',
         maxBytes: ScriptIdentity.maxBytes,
         corrupt: corrupt,
         unavailable: _storageFailure,
       );
  final ManagedBlobs<SourceFailure> _files;
  final VisitScriptPage _visit;

  @override
  Future<Uint8List> fetch(Uri url) => downloadScript(url, _visit);

  @override
  Future<void> save(ScriptIdentity identity, Uint8List bytes) {
    if (bytes.length != identity.size) return Future.error(corrupt);
    return _files.save(
      identity.sha256,
      bytes,
      (data) => verifyScript(identity, data),
    );
  }

  @override
  Future<String> readScript(Source source) {
    final identity = source.script;
    if (identity == null) return Future.error(corrupt);
    return _files.read(
      identity.sha256,
      (bytes) => verifyScript(identity, bytes),
    );
  }

  @override
  Future<void> collect(Set<String> keep) => _files.collect(
    keep,
    (digest, bytes) async => await scriptDigest(bytes) == digest,
  );
}
