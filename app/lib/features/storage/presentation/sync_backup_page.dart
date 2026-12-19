import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../library/presentation/backup_preview.dart';
import '../../tracking/tracking.dart';
import '../storage_scope.dart';

part 'cloud_controls.dart';
part 'drive_controls.dart';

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
  final _url = TextEditingController();
  final _key = TextEditingController();
  final _port = TextEditingController();
  bool _initialized = false;
  bool _failed = false;
  bool _saving = false;
  bool _obscureKey = true;
  int _localRestores = 0;
  SyncConfig? _config;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final services = AppServicesScope.maybeOf(context);
    _store = widget.store ?? services?.syncConfig ?? syncConfigStore;
    _cloud = widget.cloudStore ?? services?.cloudSync ?? cloudSyncStore;
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    _port.dispose();
    super.dispose();
  }

  void _editProject(SyncConfig config) {
    _url.text = config.singleUrl;
    _key.clear();
    _obscureKey = true;
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final config = await _store.load();
      if (!mounted) return;
      _editProject(config);
      _port.text = config.wifiSyncPort.toString();
      setState(() => _config = config);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _failure(Object error, {bool port = false}) async {
    final s = context.l10n;
    final issue = error is SyncConfigFailure
        ? error.issue
        : SyncConfigIssue.storage;
    if (issue == SyncConfigIssue.stale) {
      if (await _confirm(context, s.cloudTitle, s.syncConfigStale, s.refresh) &&
          mounted) {
        await _load();
      }
      return;
    }
    notify(context, switch (issue) {
      SyncConfigIssue.invalid when port => s.cloudPortRange,
      SyncConfigIssue.invalid ||
      SyncConfigIssue.unconfigured => s.cloudConfigError,
      SyncConfigIssue.review => s.syncConfigReview,
      _ => s.cloudStorage,
    });
  }

  Future<void> _save(
    Future<SyncConfig> Function() operation, {
    bool updateProject = false,
    bool port = false,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final next = await operation();
      if (!mounted) return;
      if (updateProject) {
        _editProject(next);
        AppServicesScope.maybeOf(context)?.invalidateSupabaseCaches();
      }
      if (port) _port.text = next.wifiSyncPort.toString();
      setState(() => _config = next);
      if (updateProject || port) {
        notify(context, context.l10n.cloudSettingsSaved);
      }
    } catch (error) {
      if (mounted) await _failure(error, port: port);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveProject(SyncConfig config) async {
    final s = context.l10n;
    if (config.hasOverrides &&
        !await _confirm(
          context,
          s.cloudSaveProject,
          s.syncConfigReplace,
          s.cloudSaveProject,
        )) {
      return;
    }
    if (!mounted) return;
    await _save(
      () => _store.project(
        config.revision,
        _url.text,
        anonKey: _key.text.isEmpty ? null : _key.text,
      ),
      updateProject: true,
    );
  }

  Future<void> _import(SyncConfig config) async {
    final s = context.l10n;
    final values = await _prompt(
      context,
      title: s.cloudImportConfig,
      hint: config.configured || config.hasOverrides
          ? s.syncConfigImportReplace
          : s.cloudImportHint,
      action: s.importAction,
      fields: [_Field('supabase-import-input', s.cloudConfigInput, lines: 6)],
    );
    if (values == null || !mounted) return;
    await _save(
      () => _store.importConfig(config.revision, values.first),
      updateProject: true,
    );
  }

  Future<void> _export(SyncConfig config) async {
    final s = context.l10n;
    if (!await _confirm(
          context,
          s.cloudExportConfig,
          s.syncConfigCopy,
          s.cloudExportConfig,
        ) ||
        !mounted ||
        _saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      final text = await _store.exportConfig(config.revision);
      if (mounted) await copyText(context, text);
    } catch (error) {
      if (mounted) await _failure(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clear(SyncConfig config) async {
    final s = context.l10n;
    if (!await _confirm(
          context,
          s.supabaseConfiguration,
          s.cloudClearProject,
          s.clear,
        ) ||
        !mounted) {
      return;
    }
    await _save(() => _store.clear(config.revision), updateProject: true);
  }

  Widget _network(SyncConfig config) {
    final s = context.l10n;
    return _Section(s.cloudNetworkTitle, [
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(s.cloudEnableLan),
        subtitle: Text(s.cloudLanHint),
        value: config.wifiSyncEnabled,
        onChanged: _saving
            ? null
            : (value) => _save(
                () => _store.update(config.revision, wifiSyncEnabled: value),
              ),
      ),
      TextField(
        controller: _port,
        textDirection: TextDirection.ltr,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: s.cloudPort),
      ),
      const SizedBox(height: Space.sm),
      _Actions([
        FilledButton(
          onPressed: _saving
              ? null
              : () {
                  final value = int.tryParse(_port.text.trim());
                  if (value == null || value < 0 || value > 0xffffffff) {
                    notify(context, s.cloudPortRange);
                    return;
                  }
                  _save(
                    () => _store.update(config.revision, wifiSyncPort: value),
                    port: true,
                  );
                },
          child: Text(s.cloudSavePort),
        ),
        TextButton(
          onPressed: _saving || !config.wifiSyncEnabled
              ? null
              : () => copyText(
                  context,
                  './tool/dev.ps1 serve -Lan -Bind 0.0.0.0:${config.wifiSyncPort}',
                ),
          child: Text(s.cloudCopyCommand(config.wifiSyncPort.toString())),
        ),
      ]),
    ]);
  }

  Widget _project(SyncConfig config) {
    final s = context.l10n;
    return _Section(s.supabaseConfiguration, [
      Text(
        config.requiresReview
            ? s.syncConfigReview
            : config.hasOverrides && config.authUrl != null
            ? s.syncConfigRouting(config.authUrl!)
            : config.configured
            ? s.cloudConfigured
            : s.cloudProjectHint,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: Space.md),
      TextField(
        key: const ValueKey('sync-project-url'),
        enabled: !_saving,
        controller: _url,
        textDirection: TextDirection.ltr,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: config.hasOverrides
              ? s.syncConfigSingleUrl
              : s.cloudProjectUrl,
        ),
      ),
      const SizedBox(height: Space.sm),
      TextField(
        key: const ValueKey('sync-project-key'),
        enabled: !_saving,
        controller: _key,
        textDirection: TextDirection.ltr,
        obscureText: _obscureKey,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: s.cloudAnonKey,
          helperText: config.hasSingleKey && !config.requiresReview
              ? s.syncConfigKeepKey
              : null,
          helperMaxLines: 5,
          suffixIcon: IconButton(
            tooltip: _obscureKey ? s.cloudShowKey : s.cloudHideKey,
            icon: Icon(
              _obscureKey
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
            onPressed: () => setState(() => _obscureKey = !_obscureKey),
          ),
        ),
      ),
      const SizedBox(height: Space.md),
      _Actions([
        FilledButton(
          onPressed: _saving ? null : () => _saveProject(config),
          child: Text(s.cloudSaveProject),
        ),
        OutlinedButton.icon(
          onPressed: _saving ? null : () => _import(config),
          icon: const Icon(Icons.file_download_outlined),
          label: Text(s.cloudImportConfig),
        ),
        if (config.configured)
          OutlinedButton.icon(
            onPressed: _saving ? null : () => _export(config),
            icon: const Icon(Icons.copy_rounded),
            label: Text(s.cloudExportConfig),
          ),
        if (config.configured || config.hasOverrides || config.requiresReview)
          TextButton(
            onPressed: _saving ? null : () => _clear(config),
            child: Text(s.clear),
          ),
      ]),
    ]);
  }

  Widget _backup(SyncConfig config) {
    final s = context.l10n;
    return _Section(s.cloudLocalTitle, [
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(s.cloudSchedule),
        subtitle: Text(s.cloudScheduleHint),
        value: config.autoBackupEnabled,
        onChanged: _saving
            ? null
            : (value) => _save(
                () => _store.update(config.revision, autoBackupEnabled: value),
              ),
      ),
      _Actions([
        for (final (hours, label) in [
          (24, s.daily),
          (72, s.cloudThreeDays),
          (168, s.weekly),
        ])
          ChoiceChip(
            label: Text(label),
            selected: config.backupIntervalHours == hours,
            onSelected: _saving
                ? null
                : (_) => _save(
                    () => _store.update(
                      config.revision,
                      backupIntervalHours: hours,
                    ),
                  ),
          ),
      ]),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(s.cloudCovers),
        value: config.includeCovers,
        onChanged: _saving
            ? null
            : (value) => _save(
                () => _store.update(config.revision, includeCovers: value),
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
                  onChanged: () {
                    if (!mounted) return;
                    setState(() => _localRestores++);
                    widget.onChanged?.call();
                  },
                ),
              ),
            ),
            icon: const Icon(Icons.settings_backup_restore_rounded),
            label: Text(s.backupManageNow),
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final config = _config;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.focusWifi ? s.cloudWifi : s.cloudTitle),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _failed
                ? _Retry(s.cloudStorage, _load)
                : config == null
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _network(config),
                        _project(config),
                        _CloudPanel(
                          localRestores: _localRestores,
                          store: _cloud,
                          config: config,
                          hasLibrary: widget.library != null,
                          onChanged: widget.onChanged,
                        ),
                        _backup(config),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children, {this.icon, this.count});
  final String title;
  final List<Widget> children;
  final IconData? icon;
  final int? count;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionHeader(title, icon: icon, count: count),
      SettingsGroup(
        children: [
          Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
    ],
  );
}

class _Actions extends StatelessWidget {
  const _Actions(this.children);
  final List<Widget> children;
  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: Space.sm, runSpacing: Space.xs, children: children);
}

class _Retry extends StatelessWidget {
  const _Retry(this.message, this.retry);
  final String message;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(Space.md),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message),
        TextButton(
          key: const ValueKey('cloud-retry'),
          onPressed: retry,
          child: Text(context.l10n.retry),
        ),
      ],
    ),
  );
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String detail,
  String action, {
  String? option,
  ValueChanged<bool>? onOption,
}) async {
  var selected = false;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(detail),
              if (option != null)
                StatefulBuilder(
                  builder: (context, rebuild) => CheckboxListTile(
                    title: Text(option),
                    value: selected,
                    contentPadding: EdgeInsets.zero,
                    onChanged: (value) {
                      rebuild(() => selected = value ?? false);
                      onOption?.call(selected);
                    },
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ctx.l10n.cancel),
            ),
            FilledButton(
              key: const ValueKey('cloud-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}

class _Field {
  const _Field(
    this.key,
    this.label, {
    this.secret = false,
    this.initial = '',
    this.lines = 1,
  });
  final String key;
  final String label;
  final bool secret;
  final String initial;
  final int lines;
}

/// Keep pasted credentials in the prompt until a single explicit handoff.
/// The fields own and dispose their controllers when the dialog is removed.
Future<List<String>?> _prompt(
  BuildContext context, {
  required String title,
  required String action,
  required List<_Field> fields,
  String? hint,
}) {
  final values = [for (final field in fields) field.initial];
  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hint != null) Text(hint),
          for (final (index, field) in fields.indexed)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm),
              child: TextFormField(
                key: ValueKey(field.key),
                initialValue: field.initial,
                maxLines: field.lines,
                obscureText: field.secret,
                autocorrect: false,
                enableSuggestions: false,
                textDirection: field.secret ? TextDirection.ltr : null,
                onChanged: (value) => values[index] = value,
                decoration: InputDecoration(labelText: field.label),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, values),
          child: Text(action),
        ),
      ],
    ),
  );
}
