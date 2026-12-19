import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../tracking/tracking.dart';
import '../domain/destination.dart';
import '../storage_scope.dart';

Future<void> showSyncAndBackupConfig(
  BuildContext context, {
  LibraryRepository? library,
  VoidCallback? onChanged,
  bool focusWifi = false,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => SyncAndBackupPage(
      library: library,
      onChanged: onChanged,
      focusWifi: focusWifi,
    ),
  ),
);

/// Unified Sync, Supabase Cloud Backup & Remote Sync Queue, Conflict
/// Resolution, Cloud OAuth (Google Drive & Trackers), Trusted Devices,
/// Automatic Local Backup, and WiFi Sync configuration screen.
class SyncAndBackupPage extends StatefulWidget {
  const SyncAndBackupPage({
    super.key,
    this.store,
    this.cloudStore,
    this.library,
    this.onChanged,
    this.focusWifi = false,
  });

  final SyncConfigStore? store;
  final CloudSyncStore? cloudStore;
  final LibraryRepository? library;
  final VoidCallback? onChanged;
  final bool focusWifi;

  @override
  State<SyncAndBackupPage> createState() => _SyncAndBackupPageState();
}

class _SyncAndBackupPageState extends State<SyncAndBackupPage> {
  late SyncConfigStore _store;
  late CloudSyncStore _cloud;
  bool _depsInitialized = false;
  final _supabaseUrl = TextEditingController();
  final _supabaseKey = TextEditingController();
  final _wifiPort = TextEditingController();
  final _googleClientId = TextEditingController();

  SyncConfig _config = const SyncConfig();
  CloudSyncState _cloudState = const CloudSyncState();
  List<GoogleDriveBackupFile> _driveBackups = const [];
  bool _loading = true;
  bool _syncing = false;
  bool _driveBusy = false;
  bool _obscureKey = true;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_depsInitialized) {
      _depsInitialized = true;
      final services = AppServicesScope.maybeOf(context);
      _store = widget.store ?? services?.syncConfig ?? syncConfigStore;
      _cloud = widget.cloudStore ?? services?.cloudSync ?? cloudSyncStore;
      _load();
    }
  }

  @override
  void dispose() {
    _supabaseUrl.dispose();
    _supabaseKey.dispose();
    _wifiPort.dispose();
    _googleClientId.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await _store.load();
    final cloud = await _cloud.load();
    if (!mounted) return;
    _supabaseUrl.text = loaded.supabaseUrl;
    _supabaseKey.text = loaded.supabaseAnonKey;
    _wifiPort.text = '${loaded.wifiSyncPort}';
    _googleClientId.text = cloud.oauth.googleClientId;
    setState(() {
      _config = loaded;
      _cloudState = cloud;
      _loading = false;
    });
  }

  Future<void> _persist(SyncConfig next, {String? toast}) async {
    await _store.save(next);
    if (!mounted) return;
    AppServicesScope.maybeOf(context)?.invalidateSupabaseCaches();
    setState(() {
      _config = next;
      _error = null;
    });
    if (toast != null) notify(context, toast);
  }

  Future<void> _saveSupabase() async {
    final url = _supabaseUrl.text.trim();
    final key = _supabaseKey.text.trim();
    final urlError = SyncConfig.validateSupabaseUrl(url);
    if (urlError != null) {
      setState(() => _error = urlError);
      return;
    }
    if (url.isNotEmpty && key.isEmpty) {
      setState(() => _error = 'Enter your Supabase anon/public key.');
      return;
    }
    await _persist(
      _config.copyWith(supabaseUrl: url, supabaseAnonKey: key),
      toast: url.isEmpty
          ? 'Supabase sync cleared.'
          : 'Supabase sync configuration saved.',
    );
  }

  Future<void> _importIReaderConfigDialog() async {
    final ctrl = TextEditingController();
    try {
      final submitted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Import IReader Supabase Config'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Paste IReader JSON ({"url":"...","key":"..."}) or local.properties / config.properties lines (single or 7-project supabase.*.url / supabase.*.key).',
              ),
              const SizedBox(height: Space.md),
              TextField(
                key: const ValueKey('supabase-import-input'),
                controller: ctrl,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Config JSON or properties',
                  hintText: 'supabase.auth.url=https://xxx.supabase.co\nsupabase.auth.key=eyJ...',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Import'),
            ),
          ],
        ),
      );
      if (submitted != true || !mounted) return;
      final imported = _config.importIReaderConfig(ctrl.text);
      if (imported == null) {
        setState(
          () => _error = 'Could not parse Supabase URL and anon key from the pasted config.',
        );
        return;
      }
      _supabaseUrl.text = imported.effectiveAuth.url;
      _supabaseKey.text = imported.effectiveAuth.anonKey;
      await _persist(
        imported,
        toast: imported.hasMultiProjectOverrides
            ? 'Imported multi-project IReader Supabase configuration.'
            : 'Imported IReader Supabase configuration.',
      );
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _exportIReaderConfig() async {
    await Clipboard.setData(ClipboardData(text: _config.exportIReaderJson()));
    if (mounted) {
      notify(context, 'Copied IReader-compatible Supabase JSON config.');
    }
  }

  Future<void> _saveWifiPort() async {
    final parsed = int.tryParse(_wifiPort.text.trim());
    if (parsed == null || parsed < 1024 || parsed > 65535) {
      setState(() => _error = 'Choose a port between 1024 and 65535.');
      return;
    }
    await _persist(
      _config.copyWith(wifiSyncPort: parsed),
      toast: 'WiFi sync port updated to $parsed.',
    );
  }

  Future<void> _copyLanCommand() async {
    final cmd = './tool/dev.ps1 serve -Bind 0.0.0.0:${_config.wifiSyncPort}';
    await Clipboard.setData(ClipboardData(text: cmd));
    if (mounted) notify(context, 'WiFi LAN server command copied.');
  }

  Future<void> _queueLibrarySnapshot() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final count = widget.library != null
        ? (await widget.library!.books()).length
        : 0;
    final next = await _cloud.enqueue(
      SyncQueueItem(
        id: 'sync-$now',
        entityType: 'library_snapshot',
        entityId: 'library',
        summary: '$count books & reading progress snapshot',
        updatedAtMs: now,
      ),
    );
    if (!mounted) return;
    setState(() => _cloudState = next);
    notify(context, 'Queued library snapshot for remote sync.');
  }

  Future<void> _syncFullLibrary() async {
    if (_syncing || widget.library == null) return;
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      final books = await widget.library!.books();
      final payloads = [
        for (final book in books)
          SyncedBookPayload(
            bookId: '${book.id}',
            sourceId: 0,
            title: book.title,
            bookUrl: 'nextreader://book/${book.id}',
            author: book.author,
            lastRead: book.lastRead.toInt(),
            favorite: book.favorite,
          ),
      ];
      final next = await _cloud.syncLibraryToSupabase(
        supabaseUrl: _config.effectiveLibrary.url,
        supabaseAnonKey: _config.effectiveLibrary.anonKey,
        books: payloads,
      );
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, next.lastResultMessage);
    } catch (err) {
      if (mounted) {
        setState(
          () => _error = err is FormatException
              ? err.message
              : 'Could not sync library to Supabase synced_books.',
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _runSyncNow() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      final next = await _cloud.runSupabaseSync(
        supabaseUrl: _config.supabaseUrl,
        supabaseAnonKey: _config.supabaseAnonKey,
      );
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, next.lastResultMessage);
    } catch (err) {
      if (mounted) {
        setState(
          () => _error = err is FormatException
              ? err.message
              : 'Could not reach Supabase sync endpoint.',
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _setConflictStrategy(ConflictStrategy strategy) async {
    final next = await _cloud.setConflictStrategy(strategy);
    if (mounted) setState(() => _cloudState = next);
  }

  Future<void> _resolveConflict(SyncConflict conflict, String choice) async {
    final next = await _cloud.resolveConflict(conflict.id, choice);
    if (!mounted) return;
    setState(() => _cloudState = next);
    notify(context, 'Conflict resolved ($choice).');
  }

  Future<void> _saveGoogleClientId() async {
    final next = await _cloud.saveGoogleOAuthConfig(
      clientId: _googleClientId.text,
    );
    if (!mounted) return;
    setState(() => _cloudState = next);
    notify(context, 'Google Drive OAuth Client ID saved.');
  }

  Future<void> _startGoogleOAuth() async {
    try {
      final saved = await _cloud.saveGoogleOAuthConfig(
        clientId: _googleClientId.text,
      );
      if (saved.oauth.googleClientId.isEmpty) {
        if (mounted) {
          setState(
            () => _error = 'Enter your Google OAuth Client ID before starting authorization.',
          );
        }
        return;
      }
      final next = await _cloud.beginGoogleOAuth();
      final authUri = next.oauth.buildGoogleDriveAuthUri();
      if (!mounted) return;
      setState(() {
        _cloudState = next;
        _error = null;
      });
      if (authUri != null) {
        await Clipboard.setData(ClipboardData(text: authUri.toString()));
        if (mounted) {
          notify(
            context,
            'Google OAuth URL copied. Open in browser and paste the nextreader://oauth/callback redirect.',
          );
        }
      }
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    }
  }

  Future<void> _verifyOAuthCallbackDialog() async {
    final ctrl = TextEditingController();
    try {
      final submitted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Verify OAuth callback'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Paste the redirected nextreader://oauth/callback?code=...&state=... URI to verify the CSRF state token and connect.',
              ),
              const SizedBox(height: Space.md),
              TextField(
                key: const ValueKey('oauth-callback-input'),
                controller: ctrl,
                decoration: const InputDecoration(
                  labelText: 'Callback URI',
                  hintText: 'nextreader://oauth/callback?code=...&state=...',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Verify'),
            ),
          ],
        ),
      );
      if (submitted != true || !mounted) return;
      final verified = _cloudState.oauth.verifyCallbackUri(ctrl.text);
      final next = await _cloud.completeOAuthCallback(ctrl.text);
      if (!mounted) return;
      setState(() {
        _cloudState = next;
        _error = null;
      });
      notify(context, 'Google Drive OAuth callback verified.');
      if (verified.code != null && verified.code!.isNotEmpty && mounted) {
        await _exchangeGoogleCodeDialog(initialCode: verified.code!);
      }
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _exchangeGoogleCodeDialog({String initialCode = ''}) async {
    final codeCtrl = TextEditingController(text: initialCode);
    final secretCtrl = TextEditingController();
    final accessCtrl = TextEditingController();
    try {
      final mode = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Connect Google Drive token'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Exchange an OAuth authorization code (requires your Client ID and optional Client Secret) or paste an OAuth access token directly.',
              ),
              const SizedBox(height: Space.md),
              TextField(
                key: const ValueKey('google-auth-code-input'),
                controller: codeCtrl,
                decoration: const InputDecoration(
                  labelText: 'Authorization code',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('google-client-secret-input'),
                controller: secretCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Client secret (optional for desktop)',
                ),
              ),
              const Divider(height: Space.lg),
              TextField(
                key: const ValueKey('google-access-token-input'),
                controller: accessCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Or paste OAuth access token',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(context, 'token'),
              child: const Text('Save token'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'exchange'),
              child: const Text('Exchange code'),
            ),
          ],
        ),
      );
      if (mode == null || !mounted) return;
      setState(() {
        _driveBusy = true;
        _error = null;
      });
      final CloudSyncState next;
      if (mode == 'token') {
        next = await _cloud.saveGoogleAccessToken(accessToken: accessCtrl.text);
      } else {
        next = await _cloud.exchangeGoogleOAuthCode(
          code: codeCtrl.text,
          clientSecret: secretCtrl.text.trim().isEmpty ? null : secretCtrl.text,
        );
      }
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, next.oauth.lastCallbackSummary);
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not reach Google OAuth token endpoint.');
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
      codeCtrl.dispose();
      secretCtrl.dispose();
      accessCtrl.dispose();
    }
  }

  Future<void> _refreshGoogleDriveToken() async {
    if (_driveBusy) return;
    setState(() {
      _driveBusy = true;
      _error = null;
    });
    try {
      final next = await _cloud.refreshGoogleDriveToken();
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, next.oauth.lastCallbackSummary);
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not refresh Google Drive OAuth token.');
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<void> _listDriveBackups() async {
    if (_driveBusy) return;
    setState(() {
      _driveBusy = true;
      _error = null;
    });
    try {
      final files = await _cloud.listGoogleDriveBackups();
      if (!mounted) return;
      setState(() => _driveBackups = files);
      notify(
        context,
        files.isEmpty
            ? 'No .nrb backups found in Google Drive appDataFolder.'
            : 'Found ${files.length} backup(s) in Google Drive.',
      );
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not list Google Drive backups.');
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<void> _uploadDriveBackup() async {
    final archive = widget.library;
    if (_driveBusy || archive == null) return;
    if (archive is! BackupArchive && archive is! RestorableBackupArchive) {
      setState(
        () => _error =
            'Current library backend does not support .nrb byte export.',
      );
      return;
    }
    setState(() {
      _driveBusy = true;
      _error = null;
    });
    try {
      final bytes = archive is RestorableBackupArchive
          ? await (archive as RestorableBackupArchive).backupBytes()
          : await (archive as BackupArchive).backupBytes();
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'NextReader-$date.nrb';
      final fileId = await _cloud.uploadGoogleDriveBackup(
        fileName: name,
        bytes: bytes,
      );
      if (!mounted) return;
      setState(() {
        _driveBackups = [
          GoogleDriveBackupFile(id: fileId, name: name),
          ..._driveBackups.where((f) => f.id != fileId),
        ];
      });
      notify(context, 'Uploaded $name to Google Drive.');
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not upload .nrb backup to Google Drive.',
        );
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<bool> _approveDriveRestore(BackupReport report) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Restore Google Drive backup?'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${report.added} ${report.added == 1 ? 'book' : 'books'} to add',
                ),
                Text('${report.duplicates} already in your library'),
                if (report.unavailable > 0)
                  Text('${report.unavailable} unavailable chapters'),
                for (final w in report.warnings)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xs),
                    child: Text(w),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Restore'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _restoreDriveBackup(GoogleDriveBackupFile file) async {
    final archive = widget.library;
    if (_driveBusy || archive is! RestorableBackupArchive) {
      if (archive is! RestorableBackupArchive) {
        setState(
          () => _error =
              'Current library backend does not support restoring .nrb bytes.',
        );
      }
      return;
    }
    setState(() {
      _driveBusy = true;
      _error = null;
    });
    try {
      final bytes = await _cloud.downloadGoogleDriveBackup(file.id);
      if (!mounted) return;
      final report = await (archive as RestorableBackupArchive).restoreBytes(
        file.name,
        bytes,
        _approveDriveRestore,
      );
      if (report != null) {
        widget.onChanged?.call();
        if (mounted) {
          notify(
            context,
            'Restored ${report.added} book(s) from ${file.name} (${report.duplicates} duplicates skipped).',
          );
        }
      }
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not restore ${file.name} from Google Drive.',
        );
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<void> _deleteDriveBackup(GoogleDriveBackupFile file) async {
    if (_driveBusy) return;
    setState(() {
      _driveBusy = true;
      _error = null;
    });
    try {
      await _cloud.deleteGoogleDriveBackup(file.id);
      if (!mounted) return;
      setState(() {
        _driveBackups = _driveBackups.where((f) => f.id != file.id).toList();
      });
      notify(context, 'Deleted ${file.name} from Google Drive.');
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not delete ${file.name} from Google Drive.',
        );
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<void> _registerCompanionDevice() async {
    final nameCtrl = TextEditingController();
    final platformCtrl = TextEditingController(text: 'Android Phone');
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Register trusted device'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('device-name-input'),
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Device name'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: platformCtrl,
                decoration: const InputDecoration(labelText: 'Platform'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Add device'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final next = await _cloud.registerDevice(
        name: nameCtrl.text,
        platform: platformCtrl.text,
      );
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, 'Trusted device registered.');
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      nameCtrl.dispose();
      platformCtrl.dispose();
    }
  }

  Future<void> _revokeDevice(TrustedDevice device) async {
    try {
      final next = await _cloud.revokeDevice(device.id);
      if (!mounted) return;
      setState(() => _cloudState = next);
      notify(context, 'Revoked "${device.name}".');
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.focusWifi ? 'WiFi Sync' : 'Sync & ${l10n.cloudBackup}',
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    children: [
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Space.md),
                          child: Card(
                            color: colors.errorContainer,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: colors.onErrorContainer,
                                ),
                              ),
                            ),
                          ),
                        ),
                      const SectionHeader('WiFi / Local Network Sync'),
                      Card(
                        color: colors.surfaceContainerLow,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SwitchListTile.adaptive(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Enable LAN WiFi access'),
                                subtitle: const Text(
                                  'Share your NextReader server across devices on the same Wi-Fi network.',
                                ),
                                value: _config.wifiSyncEnabled,
                                onChanged: (v) => _persist(
                                  _config.copyWith(wifiSyncEnabled: v),
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _wifiPort,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(
                                        labelText: 'Server port',
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: Space.sm),
                                  FilledButton.tonal(
                                    onPressed: _saveWifiPort,
                                    child: const Text('Save port'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: Space.sm),
                              OutlinedButton.icon(
                                onPressed: _copyLanCommand,
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                label: Text(
                                  'Copy LAN command (0.0.0.0:${_config.wifiSyncPort})',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(l10n.supabaseConfiguration),
                      Card(
                        color: colors.surfaceContainerLow,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                _config.hasSupabase
                                    ? 'Custom Supabase instance configured.'
                                    : 'Connect your own self-hosted or cloud Supabase project for cross-device sync.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: _config.hasSupabase
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              TextField(
                                controller: _supabaseUrl,
                                textDirection: TextDirection.ltr,
                                keyboardType: TextInputType.url,
                                decoration: const InputDecoration(
                                  labelText: 'Supabase project URL',
                                  hintText: 'https://your-project.supabase.co',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                controller: _supabaseKey,
                                textDirection: TextDirection.ltr,
                                obscureText: _obscureKey,
                                decoration: InputDecoration(
                                  labelText: 'Supabase anon key',
                                  suffixIcon: IconButton(
                                    tooltip: _obscureKey
                                        ? 'Show key'
                                        : 'Hide key',
                                    icon: Icon(
                                      _obscureKey
                                          ? Icons.visibility_outlined
                                          : Icons.visibility_off_outlined,
                                    ),
                                    onPressed: () => setState(
                                      () => _obscureKey = !_obscureKey,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              Wrap(
                                spacing: Space.sm,
                                runSpacing: Space.xs,
                                children: [
                                  FilledButton(
                                    onPressed: _saveSupabase,
                                    child: const Text('Save Supabase'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _importIReaderConfigDialog,
                                    icon: const Icon(
                                      Icons.file_download_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Import config'),
                                  ),
                                  if (_config.hasSupabase) ...[
                                    OutlinedButton.icon(
                                      onPressed: _exportIReaderConfig,
                                      icon: const Icon(
                                        Icons.copy_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Export JSON'),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        _supabaseUrl.clear();
                                        _supabaseKey.clear();
                                        _persist(
                                          _config.copyWith(
                                            supabaseUrl: '',
                                            supabaseAnonKey: '',
                                            authUrl: '',
                                            authKey: '',
                                            readingUrl: '',
                                            readingKey: '',
                                            libraryUrl: '',
                                            libraryKey: '',
                                            bookReviewsUrl: '',
                                            bookReviewsKey: '',
                                            chapterReviewsUrl: '',
                                            chapterReviewsKey: '',
                                            badgesUrl: '',
                                            badgesKey: '',
                                            analyticsUrl: '',
                                            analyticsKey: '',
                                          ),
                                          toast: 'Supabase sync cleared.',
                                        );
                                      },
                                      child: const Text('Clear'),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Remote Sync Queue & Conflicts',
                        icon: Icons.sync_problem_outlined,
                        count: _cloudState.queue.length,
                      ),
                      Card(
                        color: colors.surfaceContainerLow,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Conflict resolution policy',
                                style: theme.textTheme.labelLarge,
                              ),
                              const SizedBox(height: Space.xs),
                              Wrap(
                                spacing: Space.xs,
                                runSpacing: Space.xs,
                                children: [
                                  for (final strategy
                                      in ConflictStrategy.values)
                                    ChoiceChip(
                                      label: Text(strategy.label),
                                      selected:
                                          _cloudState.conflictStrategy ==
                                          strategy,
                                      onSelected: (_) =>
                                          _setConflictStrategy(strategy),
                                    ),
                                ],
                              ),
                              const SizedBox(height: Space.sm),
                              Text(
                                '${_cloudState.queue.length} queued · ${_cloudState.conflicts.length} conflicts'
                                '${_cloudState.lastResultMessage.isNotEmpty ? ' · ${_cloudState.lastResultMessage}' : ''}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              Wrap(
                                spacing: Space.sm,
                                runSpacing: Space.xs,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: _queueLibrarySnapshot,
                                    icon: const Icon(
                                      Icons.playlist_add_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Queue snapshot'),
                                  ),
                                  FilledButton.tonalIcon(
                                    onPressed: _syncing ? null : _runSyncNow,
                                    icon: const Icon(
                                      Icons.cloud_upload_outlined,
                                      size: 18,
                                    ),
                                    label: Text(
                                      _syncing ? 'Syncing…' : l10n.syncNow,
                                    ),
                                  ),
                                  if (widget.library != null)
                                    OutlinedButton.icon(
                                      onPressed: _syncing
                                          ? null
                                          : _syncFullLibrary,
                                      icon: const Icon(
                                        Icons.library_books_outlined,
                                        size: 18,
                                      ),
                                      label: const Text('Sync library'),
                                    ),
                                ],
                              ),
                              for (final conflict in _cloudState.conflicts) ...[
                                const Divider(height: Space.lg),
                                Text(
                                  'Conflict: ${conflict.title}',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: colors.error,
                                  ),
                                ),
                                Text(
                                  'Local: ${conflict.localSummary}\nRemote: ${conflict.remoteSummary}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: Space.xs),
                                Wrap(
                                  spacing: Space.xs,
                                  children: [
                                    OutlinedButton(
                                      onPressed: () =>
                                          _resolveConflict(conflict, 'local'),
                                      child: const Text('Keep local'),
                                    ),
                                    OutlinedButton(
                                      onPressed: () =>
                                          _resolveConflict(conflict, 'remote'),
                                      child: const Text('Keep remote'),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Cloud OAuth (Google Drive & Trackers)',
                        icon: Icons.vpn_key_outlined,
                      ),
                      Card(
                        color: colors.surfaceContainerLow,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Redirect callback: ${CloudOAuthState.callbackUri}',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.primary,
                                ),
                              ),
                              const SizedBox(height: Space.xs),
                              Text(
                                _cloudState.oauth.googleConnected
                                    ? 'Google Drive appDataFolder OAuth connected.'
                                    : 'Configure your Google OAuth Client ID (zero embedded secrets) to authorize Drive backups.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              TextField(
                                key: const ValueKey('google-client-id'),
                                controller: _googleClientId,
                                decoration: const InputDecoration(
                                  labelText: 'Google OAuth Client ID',
                                  hintText: 'xxxx.apps.googleusercontent.com',
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              Wrap(
                                spacing: Space.sm,
                                runSpacing: Space.xs,
                                children: [
                                  FilledButton.tonal(
                                    onPressed: _saveGoogleClientId,
                                    child: const Text('Save Client ID'),
                                  ),
                                  FilledButton.icon(
                                    onPressed: _startGoogleOAuth,
                                    icon: const Icon(
                                      Icons.open_in_new_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Copy OAuth URL'),
                                  ),
                                  OutlinedButton(
                                    onPressed: _verifyOAuthCallbackDialog,
                                    child: const Text('Verify callback'),
                                  ),
                                  OutlinedButton.icon(
                                    key: const ValueKey(
                                      'google-connect-token-btn',
                                    ),
                                    onPressed: _driveBusy
                                        ? null
                                        : _exchangeGoogleCodeDialog,
                                    icon: const Icon(
                                      Icons.key_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Exchange / Token'),
                                  ),
                                  if (_cloudState.oauth.hasGoogleRefreshToken)
                                    OutlinedButton.icon(
                                      onPressed: _driveBusy
                                          ? null
                                          : _refreshGoogleDriveToken,
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Refresh token'),
                                    ),
                                  if (_cloudState.oauth.googleConnected)
                                    TextButton(
                                      onPressed: () async {
                                        final next = await _cloud
                                            .disconnectGoogleDrive();
                                        if (mounted) {
                                          setState(() {
                                            _cloudState = next;
                                            _driveBackups = const [];
                                          });
                                        }
                                      },
                                      child: Text(l10n.disconnect),
                                    ),
                                  if (trackingSupported)
                                    TextButton.icon(
                                      onPressed: () =>
                                          showTrackingSettings(context),
                                      icon: const Icon(
                                        Icons.sync_outlined,
                                        size: 16,
                                      ),
                                      label: const Text('Tracker OAuth'),
                                    ),
                                ],
                              ),
                              if (_cloudState.oauth.hasGoogleAccessToken) ...[
                                const Divider(height: Space.lg),
                                Text(
                                  'Google Drive .nrb Backups (appDataFolder)',
                                  style: theme.textTheme.labelLarge,
                                ),
                                const SizedBox(height: Space.sm),
                                Wrap(
                                  spacing: Space.sm,
                                  runSpacing: Space.xs,
                                  children: [
                                    if (widget.library != null)
                                      FilledButton.tonalIcon(
                                        key: const ValueKey(
                                          'drive-upload-nrb-btn',
                                        ),
                                        onPressed: _driveBusy
                                            ? null
                                            : _uploadDriveBackup,
                                        icon: const Icon(
                                          Icons.cloud_upload_outlined,
                                          size: 18,
                                        ),
                                        label: Text(
                                          _driveBusy
                                              ? 'Working…'
                                              : 'Upload .nrb backup',
                                        ),
                                      ),
                                    OutlinedButton.icon(
                                      key: const ValueKey('drive-list-nrb-btn'),
                                      onPressed: _driveBusy
                                          ? null
                                          : _listDriveBackups,
                                      icon: const Icon(
                                        Icons.cloud_download_outlined,
                                        size: 18,
                                      ),
                                      label: const Text('List Drive backups'),
                                    ),
                                  ],
                                ),
                                for (final file in _driveBackups) ...[
                                  const SizedBox(height: Space.xs),
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    leading: const Icon(Icons.archive_outlined),
                                    title: Text(file.name),
                                    subtitle: Text('ID: ${file.id}'),
                                    trailing: Wrap(
                                      spacing: Space.xs,
                                      children: [
                                        if (widget.library
                                            is RestorableBackupArchive)
                                          TextButton(
                                            onPressed: _driveBusy
                                                ? null
                                                : () =>
                                                      _restoreDriveBackup(file),
                                            child: const Text('Restore'),
                                          ),
                                        IconButton(
                                          tooltip: 'Delete backup',
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 18,
                                          ),
                                          onPressed: _driveBusy
                                              ? null
                                              : () => _deleteDriveBackup(file),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Trusted Devices',
                        icon: Icons.devices_other_rounded,
                        count: _cloudState.activeDeviceCount,
                      ),
                      SettingsGroup(
                        children: [
                          for (final device in _cloudState.devices)
                            ListTile(
                              leading: Icon(
                                device.revoked
                                    ? Icons.block_rounded
                                    : device.isCurrent
                                    ? Icons.verified_user_rounded
                                    : Icons.devices_rounded,
                                color: device.revoked
                                    ? colors.error
                                    : device.isCurrent
                                    ? colors.primary
                                    : null,
                              ),
                              title: Text(
                                device.isCurrent
                                    ? '${device.name} (This device)'
                                    : device.name,
                              ),
                              subtitle: Text(
                                '${device.platform} · #${device.fingerprint}'
                                '${device.revoked ? ' · Revoked' : ' · Trusted'}',
                              ),
                              trailing: device.isCurrent || device.revoked
                                  ? null
                                  : TextButton(
                                      onPressed: () => _revokeDevice(device),
                                      child: Text(l10n.revoke),
                                    ),
                            ),
                          ActionTile(
                            icon: Icons.add_to_home_screen_rounded,
                            title: 'Register companion device',
                            subtitle: 'Track and revoke authorized desktop or mobile sync devices',
                            onTap: _registerCompanionDevice,
                          ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader('Automatic Local Backup'),
                      Card(
                        color: colors.surfaceContainerLow,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SwitchListTile.adaptive(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Scheduled local backups'),
                                subtitle: const Text(
                                  'Keep rolling .nrb library snapshots automatically.',
                                ),
                                value: _config.autoBackupEnabled,
                                onChanged: (v) => _persist(
                                  _config.copyWith(autoBackupEnabled: v),
                                ),
                              ),
                              const SizedBox(height: Space.xs),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  for (final hours in [24, 72, 168])
                                    ChoiceChip(
                                      label: Text(
                                        hours == 24
                                            ? 'Daily'
                                            : hours == 72
                                            ? 'Every 3 days'
                                            : 'Weekly',
                                      ),
                                      selected:
                                          _config.backupIntervalHours == hours,
                                      onSelected: (_) => _persist(
                                        _config.copyWith(
                                          backupIntervalHours: hours,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              SwitchListTile.adaptive(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Include book covers'),
                                value: _config.includeCovers,
                                onChanged: (v) => _persist(
                                  _config.copyWith(includeCovers: v),
                                ),
                              ),
                              if (widget.library case final library?)
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: OutlinedButton.icon(
                                    onPressed: () => Navigator.push<void>(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => BackupPage(
                                          library: library,
                                          onChanged: widget.onChanged ?? () {},
                                        ),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.settings_backup_restore_rounded,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Create or restore backup now',
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
