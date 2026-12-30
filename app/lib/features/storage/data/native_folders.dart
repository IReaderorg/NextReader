import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../bridge/picked_file.dart' show pickBackupDirectory;
import '../domain/destination.dart';
import 'device_setup.dart';

DeviceSetup createStorage(SharedPreferences preferences) => DeviceSetup(
  preferences,
  Platform.isAndroid || Platform.isIOS
      ? NativeFolders.mobile(temporary: getTemporaryDirectory)
      : NativeFolders.desktop(pickDirectory: pickBackupDirectory),
);

final class NativeFolders implements FolderDriver {
  NativeFolders.desktop({required Future<Uri?> Function() pickDirectory})
    : _pick = pickDirectory,
      _temporary = null;
  NativeFolders.mobile({required this._temporary}) : _pick = null;
  final Future<Uri?> Function()? _pick;
  final Future<Directory> Function()? _temporary;
  static const _channel = MethodChannel('dev.omnira.app/folders');
  static final _filename = RegExp(r'^Omnira-[0-9T-]{15,32}\.nrb$');
  static final _stage = RegExp(r'\.omnira-[a-f0-9]{32}\.tmp');
  @override
  bool get supported => true;

  Future<String> _directory(Directory root) async {
    final canonical = path.normalize(await root.resolveSymbolicLinks());
    if (!await Directory(canonical).exists()) {
      throw StateError('Folder unavailable.');
    }
    return canonical;
  }

  @override
  Future<FolderGrant?> pick() async {
    if (_pick case final pickDirectory?) {
      final uri = await pickDirectory();
      if (uri == null) return null;
      final id = await _directory(Directory(uri.toFilePath()));
      final label = path.basename(id);
      return (id: id, label: label.isEmpty ? id : label);
    }
    final selected = await _channel.invokeMapMethod<String, String>('pick');
    if (selected == null) return null;
    return (id: selected['id']!, label: selected['label']!);
  }

  @override
  Future<void> release(String id) async {
    if (_temporary != null) {
      await _channel.invokeMethod<void>('release', {'id': id});
    }
  }

  Future<bool> _isStagedFile(File file) async =>
      await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file &&
      path.equals(file.path, await file.resolveSymbolicLinks());

  @override
  Future<void> write(
    String id,
    String name,
    BackupArchive archive, {
    bool Function()? stillApproved,
  }) async {
    if (!_filename.hasMatch(name)) throw ArgumentError('Invalid backup name.');
    final mobile = _temporary;
    if (mobile == null && (!path.isAbsolute(id) || path.normalize(id) != id)) {
      throw StateError('Invalid folder grant.');
    }
    var root = await _directory(
      mobile == null ? Directory(id) : await mobile(),
    );
    if (mobile == null && !path.equals(root, id)) {
      throw StateError('Folder changed.');
    }
    if (mobile != null) {
      // Only the native owner may prepare the private staging directory.
      // Reject the general cache, sibling directories and redirected paths.
      final expected = path.join(root, 'omnira-manual-backups');
      final prepared = await _channel.invokeMethod<String>('prepareWrite', {
        'id': id,
      });
      if (prepared == null ||
          !path.equals(prepared, expected) ||
          !path.equals(await _directory(Directory(expected)), expected)) {
        throw StateError('Backup staging directory unavailable.');
      }
      root = expected;
    }
    if (stillApproved?.call() == false) throw StateError('Backup cancelled.');
    final staging = await archive.backupToFolder(
      directory: root,
      name: name,
      stageForAndroid: mobile != null,
      stillApproved: stillApproved,
    );
    if (mobile == null) {
      if (staging != null) throw StateError('Unexpected staged backup.');
      return;
    }
    // Rust removes failed exports. Only the native writer may consume the
    // staged file after dispatch. The same name can already be in use again.
    if (staging == null ||
        _stage.matchAsPrefix(staging)?.end != staging.length) {
      throw StateError('Invalid backup staging name.');
    }
    if (!await _isStagedFile(File(path.join(root, staging)))) {
      throw StateError('Backup staging file unavailable.');
    }
    if (stillApproved?.call() == false) {
      // Let the native owner consume only the checked staging file.
      // No document provider or folder grant is needed to discard it.
      await _channel.invokeMethod<void>('discardStage', {
        'name': name,
        'staging': staging,
      });
      throw StateError('Backup cancelled.');
    }
    try {
      await _channel.invokeMethod<void>('write', {
        'id': id,
        'name': name,
        'staging': staging,
      });
    } on PlatformException catch (error) {
      if (error.code != 'backup.unconfirmed') rethrow;
      throw BackupWriteUnconfirmed(error);
    }
  }
}
