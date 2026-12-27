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
import 'project_import.dart';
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

class SyncAndBackupPage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final owner =
        store ??
        AppServicesScope.maybeOf(context)?.syncConfig ??
        syncConfigStore;
    // Configuration revisions are local to their store. Replacing it must
    // retire pending reads, editor drafts and reviews, even at equal revisions.
    return _SyncSession(key: ObjectKey(owner), page: this, store: owner);
  }
}

class _SyncSession extends StatefulWidget {
  const _SyncSession({
    required super.key,
    required this.page,
    required this.store,
  });

  final SyncAndBackupPage page;
  final SyncConfigStore store;

  @override
  State<_SyncSession> createState() => _SyncAndBackupPageState();
}

class _SyncAndBackupPageState extends State<_SyncSession>
    with ProjectPromptOwner<_SyncSession> {
  PeerStore? get _peers => widget.page.peers ?? peerStore;
  SyncConfigStore get _store => widget.store;
  int _editorRevision = 0;
  final _port = TextEditingController();
  bool _failed = false;
  bool _saving = false;
  int _localRestores = 0;
  int _libraryRevision = 0;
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
    final session = _projectSession(config);
    final peers = _peers;
    bool current() => session() && !_saving && identical(peers, _peers);
    if (!current()) return;
    setState(() => _disabling = true);
    try {
      final stopped = await disableAutomaticPersonalSync(
        context,
        current: current,
        confirm: () => _confirm(
          context,
          s.providersStop,
          s.providersStopHint,
          s.disable,
          option: config.wifiSyncEnabled ? s.providersStopWifi : null,
          onOption: (value) => stopPeer = value,
          onRoute: rememberProjectPrompt,
        ),
      );
      if (mounted &&
          stopped &&
          stopPeer &&
          config.wifiSyncEnabled &&
          current()) {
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
  void initState() {
    super.initState();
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
      if (await _review(context, s.cloudTitle, s.syncConfigStale, s.refresh) &&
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

  Future<bool> _review(
    BuildContext context,
    String title,
    String detail,
    String action,
  ) => _confirm(context, title, detail, action, onRoute: rememberProjectPrompt);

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
    final current = _projectSession(config);
    final value = await ProjectImport.community.prompt(
      context,
      onRoute: rememberProjectPrompt,
      replacesProjects:
          config.configured || config.hasOverrides || config.requiresReview,
    );
    if (value == null || !current()) return;
    await _save(
      () => _store.importConfig(config.revision, value),
      updateProject: true,
    );
  }

  Future<void> _export(SyncConfig config) async {
    final s = context.l10n;
    final current = _projectSession(config);
    if (!await _review(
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
    if (!await _review(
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
      const SizedBox(height: Space.sm),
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
        confirm: _review,
      ),
      const SizedBox(height: Space.md),
      ProjectActions([
        ProjectImport.community.button(
          context,
          onPressed: _saving ? null : () => _import(config),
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
    if (!mounted ||
        _backupBusy ||
        _saving ||
        _disabling ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => _backupBusy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  void _libraryChanged(LibraryRepository? library, {bool refreshCloud = true}) {
    if (!mounted || !identical(widget.page.library, library)) return;
    setState(() {
      _libraryRevision++;
      // Cloud commands already return their own updated snapshot.
      if (refreshCloud) _localRestores++;
    });
    widget.page.onChanged?.call();
  }

  Widget _backup() {
    final s = context.l10n;
    return _Section(s.cloudLocalTitle, [
      if (SecurityScope.maybeOf(context) case final owner?
          when platformBackupSchedule.supportedPlatform)
        _ScheduledBackups(
          owner,
          _failed || _saving || widget.page.library == null ? null : _config,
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
      if (widget.page.library case final library?)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: _saving || _disabling || _backupBusy
                ? null
                : () => _runBackupAction(() async {
                    if (!identical(library, widget.page.library)) return;
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BackupPage(
                          library: library,
                          onChanged: () => _libraryChanged(library),
                        ),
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
    final page = widget.page;
    final services = AppServicesScope.maybeOf(context);
    final cloud = page.cloudStore ?? services?.cloudSync ?? cloudSyncStore;
    return Scaffold(
      appBar: AppBar(title: Text(page.focusWifi ? s.cloudWifi : s.cloudTitle)),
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
                          if (!page.focusWifi) ...[
                            _ProviderCards(
                              drive: _drive,
                              queue: _queue,
                              personal: _personal,
                              webDav: page.library == null ? null : _webDav,
                              wifi: _wifi,
                              wifiEnabled: config.wifiSyncEnabled,
                              disable: _saving || _disabling
                                  ? null
                                  : () => _disableSync(config),
                            ),
                            KeyedSubtree(
                              key: _personal,
                              child: PersonalSyncPanel(
                                key: ObjectKey(services?.personalSync),
                                config: config,
                                onChanged: () => _libraryChanged(page.library),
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
                                reviewScope: (
                                  ObjectKey(page.library),
                                  _libraryRevision,
                                ),
                                onChanged: () => _libraryChanged(page.library),
                              )
                            else
                              _Section(s.peerTitle, [Text(s.peerNative)]),
                          if (!page.focusWifi) ...[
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
                                library: page.library,
                                onChanged: () => _libraryChanged(
                                  page.library,
                                  refreshCloud: false,
                                ),
                              ),
                            ),
                          ],
                        ],
                        if (!page.focusWifi) ...[
                          KeyedSubtree(
                            key: const ValueKey('local-backup-settings'),
                            child: _backup(),
                          ),
                          if (page.library != null)
                            KeyedSubtree(
                              key: _webDav,
                              child: WebDavControls(
                                key: ObjectKey(page.library),
                                store: webDavStore,
                                backupBusy:
                                    _backupBusy || _saving || _disabling,
                                runExclusive: _runBackupAction,
                                onChanged: () => _libraryChanged(page.library),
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
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
    return false;
  }
  var answered = false;
  var selected = false;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final route = ModalRoute.of(ctx)!;
          onRoute?.call(route);
          void finish(bool approved) {
            if (answered || !route.isCurrent) return;
            answered = true;
            Navigator.pop(ctx, approved);
          }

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
                        if (answered || !route.isCurrent) return;
                        rebuild(() => selected = value ?? false);
                        onOption?.call(selected);
                      },
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => finish(false),
                child: Text(ctx.l10n.cancel),
              ),
              FilledButton(
                key: const ValueKey('cloud-confirm'),
                onPressed: () => finish(true),
                child: Text(action),
              ),
            ],
          );
        },
      ) ??
      false;
}
