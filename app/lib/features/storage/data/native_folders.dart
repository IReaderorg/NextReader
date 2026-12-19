import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../bridge/picked_file.dart' show pickBackupDirectory;
import 'device_setup.dart';

DeviceSetup createStorage(SharedPreferences preferences) => DeviceSetup(
  preferences,
  Platform.isAndroid
      ? NativeFolders.android(temporary: getTemporaryDirectory)
      : NativeFolders.desktop(pickDirectory: pickBackupDirectory),
);

final class NativeFolders implements FolderDriver {
  NativeFolders.desktop({required Future<Uri?> Function() pickDirectory})
    : _pick = pickDirectory,
      _temporary = null;
  NativeFolders.android({required this._temporary}) : _pick = null;
  final Future<Uri?> Function()? _pick;
  final Future<Directory> Function()? _temporary;
  static const _channel = MethodChannel('dev.nextreader.app/folders');
  static final _filename = RegExp(r'^NextReader-[0-9T-]{15,32}\.nrb$');
  @override
  bool get supported => true;

  @override
  Future<FolderGrant?> pick() async {
    if (_pick case final pickDirectory?) {
      final uri = await pickDirectory();
      if (uri == null) return null;
      final directory = Directory(uri.toFilePath());
      final id = path.normalize(await directory.resolveSymbolicLinks());
      if (!await Directory(id).exists()) {
        throw StateError('Folder unavailable.');
      }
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

  @override
  Future<void> write(String id, String name, Uint8List data) async {
    if (!_filename.hasMatch(name)) throw ArgumentError('Invalid backup name.');
    final mobile = _temporary;
    final root = mobile == null ? Directory(id) : await mobile();
    if (mobile == null && !path.equals(await root.resolveSymbolicLinks(), id)) {
      throw StateError('Folder changed.');
    }
    final rng = Random.secure();
    final nonce = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final staging = '.nextreader-$nonce.tmp';
    final file = await File(path.join(root.path, staging))
        .create(exclusive: true);
    try {
      await file.writeAsBytes(data, flush: true);
      if (mobile != null) {
        await _channel.invokeMethod<void>('write', {
          'id': id,
          'name': name,
          'staging': staging,
        });
      } else {
        final to = path.join(root.path, name);
        if (await FileSystemEntity.type(to, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw StateError('A file already has this name.');
        }
        await file.rename(to);
      }
    } finally {
      if (await file.exists()) await file.delete();
    }
  }
}
