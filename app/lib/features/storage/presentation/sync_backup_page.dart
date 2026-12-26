import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/text_share.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../library/presentation/backup_preview.dart';
import '../../security/security_controller.dart';
import '../../tracking/tracking.dart';
import '../storage_scope.dart';
import 'community_server.dart';
import 'personal_panel.dart';
import 'webdav_controls.dart';

part 'cloud_controls.dart';
part 'drive_controls.dart';
part 'remote_backup_picker.dart';
part 'scheduled_backups.dart';
part 'peer_controls.dart';
part 'provider_cards.dart';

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

class SyncAndBackupPage extends StatefulWidget {
  const SyncAndBackupPage({
    super.key,
    this.store,
    this.cloudStore,
    this.peers,
    this.library,
    this.onChanged,
    this.focusWifi = false,
  });

  final SyncConfigStore? store;
  final CloudSyncStore? cloudStore;
  final PeerStore? peers;
  final LibraryRepository? library;
  final VoidCallback? onChanged;
  final bool focusWifi;

  @override
  State<SyncAndBackupPage> createState() => _SyncAndBackupPageState();
}

class _SyncAndBackupPageState extends State<SyncAndBackupPage> {
  PeerStore? get _peers => widget.peers ?? peerStore;
  late SyncConfigStore _store;
  int _editorRevision = 0;
  final _port = TextEditingController();
  bool _initialized = false;
  bool _failed = false;
  bool _saving = false;
  int _localRestores = 0;
  bool _backupBusy = false;
  final _drive = GlobalKey();
  final _queue = GlobalKey();
  final _personal = GlobalKey();
  final _webDav = GlobalKey();
  final _wifi = GlobalKey();
  bool _disabling = false;

  Future<void> _disableSync(SyncConfig config) async {
    if (_saving || _disabling) return;
    final s = context.l10n;
    var stopPeer = false;
    setState(() => _disabling = true);
    try {
      final approved = await _confirm(
        context,
        s.providersStop,
        s.providersStopHint,
        s.disable,
        option: config.wifiSyncEnabled ? s.providersStopWifi : null,
        onOption: (value) => stopPeer = value,
      );
      if (!mounted ||
          !approved ||
          _config != config ||
          _saving ||
          ModalRoute.isCurrentOf(context) != true ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return;
      }
      final stopped = await disableAutomaticPersonalSync(context);
      if (mounted &&
          stopped &&
          stopPeer &&
          config.wifiSyncEnabled &&
          _config == config &&
          !_saving &&
          ModalRoute.isCurrentOf(context) == true &&
          SecurityScope.maybeOf(context)?.sealed != true) {
        await _save(
          () => _store.update(config.revision, wifiSyncEnabled: false),
        );
      }
    } finally {
      if (mounted) setState(() => _disabling = false);
    }
  }

  SyncConfig? _config;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final services = AppServicesScope.maybeOf(context);
    _store = widget.store ?? services?.syncConfig ?? syncConfigStore;
    _load();
  }

  @override
  void dispose() {
    _port.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final config = await _store.load();
      if (!mounted) return;
      _editorRevision++;
      if (_config == null || _port.text == _config!.wifiSyncPort.toString()) {
        _port.text = config.wifiSyncPort.toString();
      }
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
    final submittedPort = _port.text;
    setState(() => _saving = true);
    try {
      final next = await operation();
      if (!mounted) return;
      if (updateProject) {
        _editorRevision++;
        AppServicesScope.maybeOf(context)?.invalidateSupabaseCaches();
      }
      if (port && _port.text == submittedPort) {
        _port.text = next.wifiSyncPort.toString();
      }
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

  bool Function() _projectSession(SyncConfig config) {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    return () =>
        mounted &&
        _config == config &&
        !_failed &&
        ModalRoute.isCurrentOf(context) == true &&
        SecurityScope.maybeOf(context) == security &&
        security?.sealed != true &&
        security?.coverSession == session;
  }

  Future<void> _import(SyncConfig config) async {
    final s = context.l10n;
    final current = _projectSession(config);
    final values = await showInputPrompt(
      context,
      title: s.cloudImportConfig,
      hint: config.configured || config.hasOverrides
          ? s.syncConfigImportReplace
          : s.cloudImportHint,
      action: s.importAction,
      fields: [
        PromptField('supabase-import-input', s.cloudConfigInput, lines: 6),
      ],
    );
    if (values == null || !current()) return;
    await _save(
      () => _store.importConfig(config.revision, values.first),
      updateProject: true,
    );
  }

  Future<void> _export(SyncConfig config) async {
    final s = context.l10n;
    final current = _projectSession(config);
    if (!await _confirm(
          context,
          s.cloudExportConfig,
          s.syncConfigCopy,
          s.cloudExportConfig,
        ) ||
        !current() ||
        _saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      final text = await _store.exportConfig(config.revision);
      if (mounted && current()) await copyText(context, text);
    } catch (error) {
      if (mounted) await _failure(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clear(SyncConfig config) async {
    final s = context.l10n;
    final current = _projectSession(config);
    if (!await _confirm(
          context,
          s.supabaseConfiguration,
          s.cloudClearProject,
          s.clear,
        ) ||
        !current()) {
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
        subtitle: Text(_peers == null ? s.cloudLanHint : s.peerEnable),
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

  Widget _setup(SyncConfig config) {
    final s = context.l10n;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(s.syncSetupGuide),
      children: [
        Text(s.syncSetupDatabase),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: () =>
                copyText(context, 'https://github.com/IReaderorg/IReader'),
            icon: const Icon(Icons.copy_rounded),
            label: Text(s.syncCopyRepository),
          ),
        ),
        Text(s.syncSetupAccount),
        const SizedBox(height: Space.sm),
        Text(s.syncSetupScope),
        if (config.configured && !config.requiresReview) ...[
          const Divider(),
          if (config.authUrl case final url?) ...[
            Text(s.signIn),
            SelectableText(url, textDirection: TextDirection.ltr),
            _Actions([
              if (canShareText)
                TextButton.icon(
                  onPressed: _saving
                      ? null
                      : () async {
                          final result = await shareText(url);
                          if (mounted &&
                              result == TextShareResult.unavailable) {
                            notify(context, s.statsShareUnavailable);
                          }
                        },
                  icon: const Icon(Icons.share_outlined),
                  label: Text(s.syncShareUrl),
                ),
              TextButton(
                onPressed: _saving ? null : () => copyText(context, url),
                child: Text(s.syncCopyUrl),
              ),
            ]),
          ],
          if (config.readingUrl case final url?) ...[
            Text(s.readingProgressSyncAcrossDevices),
            SelectableText(url, textDirection: TextDirection.ltr),
          ],
          if (config.libraryUrl case final url?) ...[
            Text(s.cloudSyncLibrary),
            SelectableText(url, textDirection: TextDirection.ltr),
          ],
        ],
        const SizedBox(height: Space.sm),
      ],
    );
  }

  Widget _project(SyncConfig config) {
    final s = context.l10n;
    return _Section(s.personalCommunity, [
      Text(s.personalCommunityDescription),
      _setup(config),
      CommunityServerEditor(
        key: ValueKey(_editorRevision),
        store: _store,
        config: config,
        enabled: !_saving && !_disabling,
        onBusy: (busy) {
          if (mounted) setState(() => _saving = busy);
        },
        onSaved: (next) => setState(() => _config = next),
        reload: _load,
        confirm: _confirm,
      ),
      const SizedBox(height: Space.md),
      _Actions([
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

  // Acquire synchronously so even taps before the next rebuild cannot start
  // another provider action while a transfer or review is pending.
  Future<void> _runBackupAction(Future<void> Function() action) async {
    if (!mounted || _backupBusy || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => _backupBusy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  void _restored() {
    if (!mounted) return;
    setState(() => _localRestores++);
    widget.onChanged?.call();
  }

  Widget _backup() {
    final s = context.l10n;
    return _Section(s.cloudLocalTitle, [
      if (SecurityScope.maybeOf(context) case final owner?
          when platformBackupSchedule.supportedPlatform)
        _ScheduledBackups(
          owner,
          _failed || _saving || widget.library == null ? null : _config,
        )
      else
        Text(s.cloudManualBackup),
      if (_config case final config? when !_failed)
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(s.cloudCovers),
          subtitle: Text(s.cloudManualCovers),
          value: config.includeCovers,
          onChanged: _saving
              ? null
              : (value) => _save(
                  () => _store.update(config.revision, includeCovers: value),
                ),
        ),
      const SizedBox(height: Space.sm),
      if (widget.library case final library?)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: _saving || _backupBusy
                ? null
                : () => _runBackupAction(() async {
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            BackupPage(library: library, onChanged: _restored),
                      ),
                    );
                  }),
            icon: const Icon(Icons.settings_backup_restore_rounded),
            label: Text(s.backupManageNow),
          ),
        )
      else
        Text(s.cloudBackupLocation),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final config = _config;
    final cloud =
        widget.cloudStore ??
        AppServicesScope.maybeOf(context)?.cloudSync ??
        cloudSyncStore;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.focusWifi ? s.cloudWifi : s.cloudTitle),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: config == null && !_failed
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_failed)
                          _Retry(s.cloudStorage, _load)
                        else if (config != null) ...[
                          if (!widget.focusWifi) ...[
                            _ProviderCards(
                              drive: _drive,
                              queue: _queue,
                              personal: _personal,
                              webDav: widget.library == null ? null : _webDav,
                              wifi: _wifi,
                              wifiEnabled: config.wifiSyncEnabled,
                              disable: _saving || _disabling
                                  ? null
                                  : () => _disableSync(config),
                            ),
                            KeyedSubtree(
                              key: _personal,
                              child: PersonalSyncPanel(
                                config: config,
                                onChanged: widget.onChanged,
                              ),
                            ),
                          ],
                          KeyedSubtree(key: _wifi, child: _network(config)),
                          if (config.wifiSyncEnabled)
                            if (_peers case final store?)
                              _PeerControls(
                                key: ValueKey(config.wifiSyncPort),
                                store: store,
                                port: config.wifiSyncPort,
                                onChanged: widget.onChanged,
                              )
                            else
                              _Section(s.peerTitle, [Text(s.peerNative)]),
                          if (!widget.focusWifi) ...[
                            KeyedSubtree(
                              key: const ValueKey('community-project'),
                              child: _project(config),
                            ),
                            KeyedSubtree(
                              key: _drive,
                              child: _CloudPanel(
                                key: ObjectKey(cloud),
                                queueAnchor: _queue,
                                backupBusy:
                                    _backupBusy || _saving || _disabling,
                                runExclusive: _runBackupAction,
                                localRestores: _localRestores,
                                store: cloud,
                                config: config,
                                hasLibrary: widget.library != null,
                                onChanged: widget.onChanged,
                              ),
                            ),
                          ],
                        ],
                        if (!widget.focusWifi) ...[
                          KeyedSubtree(
                            key: const ValueKey('local-backup-settings'),
                            child: _backup(),
                          ),
                          if (widget.library != null)
                            KeyedSubtree(
                              key: _webDav,
                              child: WebDavControls(
                                store: webDavStore,
                                backupBusy: _backupBusy,
                                runExclusive: _runBackupAction,
                                onChanged: _restored,
                              ),
                            ),
                        ],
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
  String? subject,
  String? option,
  ValueChanged<bool>? onOption,
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) async {
  var selected = false;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) {
          onRoute?.call(ModalRoute.of(ctx)!);
          return AlertDialog(
            title: Text(title),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (subject != null) ...[
                  MetadataLabel(subject),
                  const SizedBox(height: Space.sm),
                ],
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
          );
        },
      ) ??
      false;
}
