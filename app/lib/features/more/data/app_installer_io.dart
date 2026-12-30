import 'dart:io' show Platform;
import 'dart:math' show Random;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../../bridge/api_client_io.dart' as api;
import '../../../bridge/engine.dart' show ensureEngine, useTestStores;
import '../../../bridge/picked_file.dart' show pickBackupDirectory;
import '../../../platform/display.dart';
import '../domain/app_updates.dart';

final class PlatformAppInstaller implements AppInstaller {
  const PlatformAppInstaller();

  @override
  InstallTarget get target {
    if (Platform.isAndroid) return InstallTarget.android;
    if (Platform.isWindows) return InstallTarget.windows;
    if (Platform.isIOS) return InstallTarget.ios;
    return InstallTarget.external;
  }

  @override
  Future<String> installedVersion(String fallback) async {
    if (useTestStores || !(Platform.isAndroid || Platform.isWindows)) {
      return fallback;
    }
    try {
      final version = await DeviceDisplay.channel.invokeMethod<String>(
        'appVersion',
      );
      if (version == null || version.isEmpty) throw ReleaseIssue.version;
      return version;
    } catch (_, stack) {
      Error.throwWithStackTrace(ReleaseIssue.version, stack);
    }
  }

  @override
  UpdateTransfer start({required String installed, required String version}) {
    if (useTestStores || !(Platform.isAndroid || Platform.isWindows)) {
      throw PackageIssue.unsupported;
    }
    return _NativeTransfer(installed, version);
  }

  @override
  Future<void> openSettings() async {
    if (useTestStores || !Platform.isAndroid) throw PackageIssue.unsupported;
    try {
      await DeviceDisplay.channel.invokeMethod<void>('appUpdatePermission');
    } catch (error, stack) {
      _failure(error, stack);
    }
  }
}

Never _failure(Object error, StackTrace stack) {
  if (error is PackageIssue) Error.throwWithStackTrace(error, stack);
  final code = error is PlatformException ? error.code : error.toString();
  final issue = switch (code) {
    'update.signature' || 'signature' => PackageIssue.signature,
    'incompatible' => PackageIssue.incompatible,
    'update.network' => PackageIssue.network,
    'update.limited' => PackageIssue.limited,
    'update.missing' => PackageIssue.missing,
    'update.busy' || 'busy' => PackageIssue.busy,
    'update.storage' => PackageIssue.storage,
    'update.exists' => PackageIssue.exists,
    'permission' => PackageIssue.permission,
    'unsupported' || 'update.unsupported' => PackageIssue.unsupported,
    'cancelled' || 'update.cancelled' => PackageIssue.cancelled,
    _ => PackageIssue.installer,
  };
  Error.throwWithStackTrace(issue, stack);
}

String _newOperation() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

final class _NativeTransfer implements UpdateTransfer {
  _NativeTransfer(this._installed, this._version);

  final String _installed;
  final String _version;
  final String _id = _newOperation();
  bool _discarded = false;
  bool _requested = false;
  bool _installing = false;

  @override
  late final Future<void> verified = _download();

  Future<void> _download() async {
    try {
      await ensureEngine();
      if (_discarded) throw PackageIssue.cancelled;
      final cache = await getTemporaryDirectory();
      if (_discarded) throw PackageIssue.cancelled;
      _requested = true;
      await api.appUpdateDownload(
        operationId: _id,
        cacheDir: cache.path,
        currentVersion: _installed,
        version: _version,
        approved: true,
      );
      if (_discarded) {
        // The engine may have started after an earlier discard request.
        await _release();
        throw PackageIssue.cancelled;
      }
    } catch (error, stack) {
      _failure(error, stack);
    }
  }

  @override
  Future<String?> install({required bool Function() isCurrent}) async {
    if (_installing) throw PackageIssue.busy;
    _installing = true;
    void check() {
      if (_discarded || !isCurrent()) throw PackageIssue.cancelled;
    }

    try {
      check();
      await verified;
      check();
      var directory = '';
      if (Platform.isWindows) {
        final folder = await pickBackupDirectory();
        if (folder == null) throw PackageIssue.dismissed;
        if (!folder.isScheme('file') || folder.host.isNotEmpty) {
          throw PackageIssue.storage;
        }
        directory = folder.toFilePath();
        check();
      }
      final path = await api.appUpdateInstall(
        operationId: _id,
        version: _version,
        destination: directory,
        approved: true,
      );
      if (Platform.isWindows) return path;
      check();
      await DeviceDisplay.channel.invokeMethod<void>('installAppUpdate', {
        'id': _id,
        'file': path,
        'version': _version,
      });
      return null;
    } catch (error, stack) {
      _failure(error, stack);
    } finally {
      _installing = false;
    }
  }

  Future<void> _release() async {
    try {
      await api.appUpdateDiscard(operationId: _id);
    } catch (_) {
      // The native owner also expires unclaimed operations.
    }
  }

  @override
  Future<void> discard() async {
    if (_discarded) return;
    _discarded = true;
    if (Platform.isAndroid && _installing) {
      try {
        await DeviceDisplay.channel.invokeMethod<void>('cancelAppUpdate', _id);
      } on PlatformException {
        // Activity teardown cancels its own pending install.
      } on MissingPluginException {
        // The engine can still discard the download after a detached window.
      }
    }
    if (_requested) await _release();
  }
}
