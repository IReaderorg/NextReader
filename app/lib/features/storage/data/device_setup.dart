import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/destination.dart';

typedef FolderGrant = ({String id, String label});

abstract interface class FolderDriver {
  bool get supported;
  Future<FolderGrant?> pick();
  Future<void> release(String id);
  Future<void> write(
    String id,
    String name,
    BackupArchive archive, {
    bool Function()? stillApproved,
  });
}

/// One private preference holds the setup state and a reference to the grant.
/// A cancelled or failed change must not drop the last working destination.
final class DeviceSetup implements BackupDestination {
  DeviceSetup(this._preferences, this._driver) {
    try {
      final raw = _preferences.getString(_key);
      if (raw == null) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['schema'] != 1) return;
      if (data case {'id': final String id, 'label': final String name}
          when _driver.supported) {
        if (id.isNotEmpty && name.trim().isNotEmpty) {
          _grant = (id: id, label: name);
        }
      }
      _completed = data['complete'] == true;
      _cloudSync = canSync && data['cloud'] == true;
      _shareTranslations = canShareTranslations && data['translations'] == true;
    } catch (_) {
      // A damaged choice reopens setup. Never infer consent on recovery.
    }
  }
  static const _key = 'device.setup.v1';
  final SharedPreferences _preferences;
  final FolderDriver _driver;
  FolderGrant? _grant;
  bool _completed = false,
      _busy = false,
      _cloudSync = false,
      _shareTranslations = false;
  @override
  bool get completed => _completed;
  @override
  String? get label => _grant?.label;
  @override
  bool get canChooseFolder => _driver.supported;
  @override
  bool get canSync => false;
  @override
  bool get canShareTranslations => false;
  bool get cloudSync => _cloudSync;
  bool get shareTranslations => _shareTranslations;

  Future<T> _run<T>(Future<T> Function() op) async {
    if (_busy) throw StateError('Storage in use.');
    _busy = true;
    try {
      return await op();
    } finally {
      _busy = false;
    }
  }

  Future<void> _save(
    FolderGrant? next, {
    bool? done,
    bool? sync,
    bool? share,
  }) async {
    final old = _grant;
    final state = jsonEncode({
      'schema': 1,
      'complete': done ?? _completed,
      'cloud': sync ?? _cloudSync,
      'translations': share ?? _shareTranslations,
      if (next != null) ...{'id': next.id, 'label': next.label},
    });
    try {
      if (!await _preferences.setString(_key, state)) {
        throw StateError('Could not save the folder.');
      }
    } catch (_) {
      if (next != null && next.id != old?.id) await _release(next.id);
      await _preferences.reload();
      rethrow;
    }
    _grant = next;
    _completed = done ?? _completed;
    _cloudSync = sync ?? _cloudSync;
    _shareTranslations = share ?? _shareTranslations;
    if (old != null && old.id != next?.id) await _release(old.id);
  }

  Future<void> _release(String id) async {
    try {
      await _driver.release(id);
    } catch (_) {
      // The provider might already have revoked this permission.
    }
  }

  @override
  Future<String?> chooseFolder() => _run(() async {
    if (!canChooseFolder) return null;
    final grant = await _driver.pick();
    if (grant == null) return null;
    if (grant.id.isEmpty || grant.label.trim().isEmpty) {
      if (grant.id.isNotEmpty && grant.id != _grant?.id) {
        await _release(grant.id);
      }
      throw StateError('Invalid backup folder.');
    }
    await _save(grant);
    return grant.label;
  });

  @override
  Future<void> useAppStorage() => _run(() => _save(null));

  @override
  Future<void> complete({
    required bool cloudSync,
    required bool shareTranslations,
  }) => _run(
    () => _save(
      _grant,
      done: true,
      sync: canSync && cloudSync,
      share: canShareTranslations && shareTranslations,
    ),
  );

  @override
  Future<void> write(BackupArchive archive, {bool Function()? stillApproved}) =>
      _run(() async {
        final grant = _grant;
        if (grant == null) throw StateError('Choose a backup location.');
        final date = DateTime.now().toUtc().toIso8601String().replaceAll(
          RegExp('[^T0-9-]'),
          '',
        );
        await _driver.write(
          grant.id,
          'NextReader-$date.nrb',
          archive,
          stillApproved: stillApproved,
        );
      });
}
