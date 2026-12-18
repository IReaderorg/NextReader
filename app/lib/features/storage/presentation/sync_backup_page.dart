import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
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

/// Unified Sync, Supabase Cloud Backup, Automatic Local Backup, and WiFi Sync
/// configuration screen modeled after IReader's Settings layout.
class SyncAndBackupPage extends StatefulWidget {
  const SyncAndBackupPage({
    super.key,
    this.store,
    this.library,
    this.onChanged,
    this.focusWifi = false,
  });

  final SyncConfigStore? store;
  final LibraryRepository? library;
  final VoidCallback? onChanged;
  final bool focusWifi;

  @override
  State<SyncAndBackupPage> createState() => _SyncAndBackupPageState();
}

class _SyncAndBackupPageState extends State<SyncAndBackupPage> {
  late final SyncConfigStore _store = widget.store ?? syncConfigStore;
  final _supabaseUrl = TextEditingController();
  final _supabaseKey = TextEditingController();
  final _wifiPort = TextEditingController();

  SyncConfig _config = const SyncConfig();
  bool _loading = true;
  bool _obscureKey = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _supabaseUrl.dispose();
    _supabaseKey.dispose();
    _wifiPort.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await _store.load();
    if (!mounted) return;
    _supabaseUrl.text = loaded.supabaseUrl;
    _supabaseKey.text = loaded.supabaseAnonKey;
    _wifiPort.text = '${loaded.wifiSyncPort}';
    setState(() {
      _config = loaded;
      _loading = false;
    });
  }

  Future<void> _persist(SyncConfig next, {String? toast}) async {
    await _store.save(next);
    if (!mounted) return;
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.focusWifi ? 'WiFi Sync' : 'Sync & Cloud Backup'),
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
                      const SectionHeader('Supabase Configuration'),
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
                              Row(
                                children: [
                                  FilledButton(
                                    onPressed: _saveSupabase,
                                    child: const Text('Save Supabase'),
                                  ),
                                  if (_config.hasSupabase) ...[
                                    const SizedBox(width: Space.sm),
                                    TextButton(
                                      onPressed: () {
                                        _supabaseUrl.clear();
                                        _supabaseKey.clear();
                                        _saveSupabase();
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
