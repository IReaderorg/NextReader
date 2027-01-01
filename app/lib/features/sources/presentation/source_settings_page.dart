import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/design/controls.dart' hide notify;
import 'package:omnira/design/navigation.dart';
import 'package:omnira/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_preferences.dart';
import '../domain/wasm_backend.dart';
import '../source_services.dart';
import 'shared.dart';
import 'source_access.dart' show reviewSourceAccess;
import 'source_badge.dart';
import 'source_site.dart';
import 'user_agent_dialog.dart';

part 'source_preference_controls.dart';

const _requestDelaySettingKey = '__omnira_request_delay_ms';
const _requestDelayPresets = <int>[0, 500, 1500, 3000];

/// A declared schema replaces the legacy editor completely. Errors keep
/// both paths closed until a successful read of the current installation.
class SourceSettingsPage extends StatefulWidget {
  const SourceSettingsPage({
    super.key,
    required this.source,
    this.backend,
    this.registry,
  });

  final Source source;
  final WasmSourceBackend? backend;
  final SourceRegistry? registry;

  @override
  State<SourceSettingsPage> createState() => _SourceSettingsPageState();
}

class _SourceSettingsPageState extends State<SourceSettingsPage> {
  WasmSourceBackend get _backend {
    final backend = widget.backend ?? widget.registry?.repository;
    return backend is WasmSourceBackend ? backend : wasmBackend;
  }

  bool _saving = false, _loading = true, _loaded = false;
  int _revision = 0;
  Object? _failure;
  List<SourceSetting> _entries = const [];
  SourcePreferences? _preferences;
  UserAgentConfig? _userAgent;
  int _requestDelayMs = 0;

  bool get _installed =>
      widget.registry == null ||
      identical(widget.registry!.find(widget.source.id)?.source, widget.source);
  bool get _ready => _loaded && !_loading && _failure == null && _installed;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(SourceSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source ||
        widget.registry != oldWidget.registry ||
        widget.backend != oldWidget.backend) {
      _reload();
    }
  }

  Future<void> _reload() async {
    final revision = ++_revision;
    final source = widget.source;
    final backend = _backend;
    setState(() {
      _loading = true;
      _loaded = false;
      _saving = false;
      _failure = null;
      _preferences = null;
      _userAgent = null;
      _entries = const [];
    });
    try {
      if (widget.registry case final registry?) await registry.load();
      if (!mounted || revision != _revision || !_installed) return;
      final Object store = backend;
      final preferences = store is SourcePreferenceStore
          ? await store.sourcePreferences(source)
          : null;
      if (!mounted || revision != _revision || !_installed) return;
      List<SourceSetting> rawSettings = const [];
      try {
        rawSettings = await backend.getSettings(source.id);
      } catch (_) {
        if (preferences == null) rethrow;
      }
      if (!mounted || revision != _revision || !_installed) return;
      var requestDelayMs = 0;
      final legacy = <SourceSetting>[];
      for (final entry in rawSettings) {
        if (entry.key == _requestDelaySettingKey) {
          requestDelayMs = (int.tryParse(entry.value.trim()) ?? 0).clamp(
            0,
            10000,
          );
        } else if (preferences == null) {
          legacy.add(entry);
        }
      }
      UserAgentConfig? userAgent;
      if (store is SourceUserAgentControls) {
        try {
          userAgent = await store.userAgentConfig(sourceId: source.id);
        } catch (_) {
          userAgent = null;
        }
      }
      if (!mounted || revision != _revision || !_installed) return;
      _preferences = preferences;
      _entries = legacy;
      _userAgent = userAgent;
      _requestDelayMs = requestDelayMs;
      _loaded = true;
    } catch (error) {
      if (mounted && revision == _revision) _failure = error;
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  String _message(AppStrings s, Object error) =>
      error is SourcePreferenceFailure
      ? switch (error.issue) {
          SourcePreferenceIssue.stale => s.sourcePreferenceStale,
          SourcePreferenceIssue.invalid => s.sourcePreferenceInvalid,
          SourcePreferenceIssue.unavailable => s.safeSourceSettingsRead,
        }
      : sourceMessage(s, error);

  bool Function() _approval() {
    final revision = _revision;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    return () =>
        mounted &&
        revision == _revision &&
        _ready &&
        route?.isCurrent == true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session;
  }

  Future<void> _edit({SourceSetting? existing}) async {
    final approved = _approval();
    if (_saving || _preferences != null || !approved()) return;
    final result = await showDialog<SourceSetting>(
      context: context,
      builder: (_) => _SettingDialog(existing: existing),
    );
    if (result == null || !mounted || !approved() || _preferences != null) {
      return;
    }
    setState(() => _saving = true);
    try {
      await _backend.setSetting(widget.source.id, result.key, result.value);
      if (!mounted || !approved()) return;
      notify(context, context.l10n.cloudSettingsSaved);
      await _reload();
    } catch (err) {
      if (mounted) notify(context, sourceMessage(context.l10n, err));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _change(SourcePreference item, [List<String>? direct]) async {
    final snapshot = _preferences;
    final Object store = _backend;
    final approved = _approval();
    if (_saving ||
        snapshot == null ||
        !approved() ||
        store is! SourcePreferenceStore ||
        !item.visible) {
      return;
    }
    if (item.kind == SourcePreferenceKind.login ||
        item.kind == SourcePreferenceKind.secret) {
      final registry = widget.registry ?? sourceRegistry;
      final entry = registry.find(widget.source.id);
      final Object controls = store;
      if (controls is! SourceRequestControls ||
          entry == null ||
          !entry.enabled ||
          !identical(entry.source, widget.source) ||
          item.origin == null) {
        return;
      }
      setState(() => _saving = true);
      try {
        await reviewSourceAccess(
          context,
          registry: registry,
          entry: entry,
          backend: controls,
          origin: item.origin!,
          requireCookies: item.kind == SourcePreferenceKind.login,
          requireToken: item.kind == SourcePreferenceKind.secret,
        );
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }
    if (item.kind == SourcePreferenceKind.group) return;
    final values =
        direct ?? await sheet<List<String>>(context, _PreferenceEditor(item));
    if (!mounted || values == null || !approved() || snapshot != _preferences) {
      return;
    }
    setState(() => _saving = true);
    try {
      final updated = await store.editPreference(
        widget.source,
        revision: snapshot.revision,
        key: item.key,
        values: values,
        approved: approved,
      );
      if (!mounted || snapshot != _preferences) return;
      if (!approved()) {
        await _reload();
        return;
      }
      setState(() => _preferences = updated);
      notify(context, context.l10n.cloudSettingsSaved);
    } catch (error) {
      if (!mounted || snapshot != _preferences) return;
      notify(context, _message(context.l10n, error));
      if (error is SourcePreferenceFailure &&
          error.issue == SourcePreferenceIssue.stale) {
        await _reload();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _requestPaceLabel(AppStrings s, int ms) => switch (ms) {
    <= 0 => s.networkRequestPaceOff,
    <= 500 => s.networkRequestPaceGentle,
    <= 1500 => s.networkRequestPaceSlow,
    _ => s.networkRequestPaceVerySlow,
  };

  Future<void> _editRequestPace() async {
    final approved = _approval();
    if (_saving || !approved()) return;
    final s = context.l10n;
    final selected = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(s.networkRequestPace),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.networkRequestPaceHint,
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
            const SizedBox(height: Space.sm),
            RadioGroup<int>(
              groupValue: _requestDelayPresets.contains(_requestDelayMs)
                  ? _requestDelayMs
                  : _requestDelayPresets.last,
              onChanged: (value) {
                if (value != null) Navigator.pop(dialogContext, value);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final preset in _requestDelayPresets)
                    RadioListTile<int>(
                      value: preset,
                      title: Text(_requestPaceLabel(s, preset)),
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(s.cancel),
          ),
        ],
      ),
    );
    if (selected == null ||
        selected == _requestDelayMs ||
        !mounted ||
        !approved()) {
      return;
    }
    setState(() => _saving = true);
    try {
      await _backend.setSetting(
        widget.source.id,
        _requestDelaySettingKey,
        selected.toString(),
      );
      if (!mounted || !approved()) return;
      setState(() => _requestDelayMs = selected);
      notify(context, context.l10n.networkRequestPaceSaved);
    } catch (err) {
      if (mounted) notify(context, sourceMessage(context.l10n, err));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editUserAgent({required bool global}) async {
    final Object store = _backend;
    final current = _userAgent;
    final approved = _approval();
    if (_saving ||
        current == null ||
        store is! SourceUserAgentControls ||
        !approved()) {
      return;
    }
    final result = await showUserAgentDialog(
      context,
      title: global
          ? context.l10n.networkAgentGlobal
          : context.l10n.networkAgentSource,
      initialValue: global
          ? (current.globalUserAgent ?? '')
          : (current.sourceUserAgent ?? ''),
      defaultValue: current.defaultUserAgent,
    );
    if (result == null || !mounted || !approved()) return;
    setState(() => _saving = true);
    try {
      final updated = await store.setUserAgent(
        sourceId: global ? null : widget.source.id,
        userAgent: result.isEmpty ? null : result,
      );
      if (!mounted || !approved()) return;
      final refreshed = global
          ? await store.userAgentConfig(sourceId: widget.source.id)
          : updated;
      if (!mounted || !approved()) return;
      setState(() => _userAgent = refreshed);
      notify(context, context.l10n.networkAgentSaved);
    } catch (err) {
      if (mounted) notify(context, sourceMessage(context.l10n, err));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.registry?.changes,
    builder: (context, _) => _body(context),
  );

  Widget _body(BuildContext context) {
    final s = context.l10n;
    final source = widget.source;
    final digest = source.sha256.length >= 16
        ? '${source.sha256.substring(0, 16)}…'
        : source.sha256;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.safeSettingsTitle(source.name)),
        actions: [
          if (!_saving)
            SourceSiteButton(
              registry: widget.registry ?? sourceRegistry,
              source: source,
            ),
          if (_ready && _preferences == null)
            IconButton(
              tooltip: s.safeSettingsAdd,
              onPressed: _saving ? null : () => _edit(),
              icon: const Icon(Icons.add_rounded),
            )
          else if (_ready)
            IconButton(
              tooltip: s.refresh,
              onPressed: _saving ? null : _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: SourceBody(
        child: ListView(
          padding: const EdgeInsets.all(Space.lg),
          children: [
            if (_saving) const LinearProgressIndicator(),
            SectionHeader(s.safeSettingsPreferences),
            if (_loading)
              const LinearProgressIndicator()
            else if (!_ready)
              SourceMessage(
                _failure == null
                    ? s.sourcePreferenceStale
                    : _message(s, _failure!),
                retry: _saving ? null : _reload,
              )
            else if (_preferences case final preferences?)
              _PreferenceFields(
                items: preferences.items,
                source: source,
                registry: widget.registry ?? sourceRegistry,
                backend: _backend,
                saving: _saving,
                onChange: _change,
              )
            else ...[
              Text(s.sourcePreferenceHint),
              const SizedBox(height: Space.md),
              SettingsGroup(
                children: [
                  if (_entries.isEmpty)
                    ListTile(
                      leading: const Icon(Icons.tune_rounded),
                      title: Text(s.safeSettingsEmpty),
                      subtitle: Text(s.safeSettingsHint),
                      trailing: FilledButton.tonalIcon(
                        onPressed: _saving ? null : () => _edit(),
                        icon: const Icon(Icons.add_rounded),
                        label: Text(s.add),
                      ),
                    ),
                  for (final entry in _entries)
                    ActionTile(
                      icon: Icons.tune_rounded,
                      title: entry.key,
                      subtitle: entry.value.isEmpty
                          ? s.safeSettingsBlank
                          : entry.value,
                      onTap: _saving ? null : () => _edit(existing: entry),
                    ),
                ],
              ),
            ],
            if (_ready) ...[
              const SizedBox(height: Space.lg),
              SectionHeader(s.networkAgent),
              SettingsGroup(
                children: [
                  ActionTile(
                    icon: Icons.speed_rounded,
                    title: s.networkRequestPace,
                    subtitle: _requestPaceLabel(s, _requestDelayMs),
                    onTap: _saving ? null : _editRequestPace,
                  ),
                  if (_userAgent != null) ...[
                    ActionTile(
                      icon: Icons.devices_other_rounded,
                      title: s.networkAgentSource,
                      subtitle:
                          _userAgent!.sourceUserAgent ??
                          (_userAgent!.globalUserAgent != null
                              ? '${s.networkAgentInherited}\n${_userAgent!.effectiveUserAgent}'
                              : '${s.networkAgentDefault}\n${_userAgent!.defaultUserAgent}'),
                      onTap: _saving
                          ? null
                          : () => _editUserAgent(global: false),
                    ),
                    ActionTile(
                      icon: Icons.public_rounded,
                      title: s.networkAgentGlobal,
                      subtitle:
                          _userAgent!.globalUserAgent ??
                          '${s.networkAgentDefault}\n${_userAgent!.defaultUserAgent}',
                      onTap: _saving
                          ? null
                          : () => _editUserAgent(global: true),
                    ),
                  ],
                ],
              ),
            ],
            const SizedBox(height: Space.lg),
            SectionHeader(s.safeSettingsDetails),
            SettingsGroup(
              children: [
                ListTile(
                  leading: SourceBadge.current(
                    widget.registry ?? sourceRegistry,
                    source,
                    size: 44,
                  ),
                  title: Text(source.name),
                  subtitle: Text(
                    [
                      s.sourceInstallSummary(
                        source.id,
                        source.language,
                        source.version,
                      ),
                      ?sourceRoleLabel(s, source),
                    ].join('\n'),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.verified_user_outlined),
                  title: Text(s.safeSettingsOrigins),
                  subtitle: Text(source.effectiveOrigins.join('\n')),
                ),
                if (source.coverOrigins.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.image_outlined),
                    title: Text(s.safeSettingsCovers),
                    subtitle: Text(source.coverOrigins.join('\n')),
                  ),
                if (digest.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.fingerprint_rounded),
                    title: Text(s.safeSettingsDigest),
                    subtitle: Text(digest),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingDialog extends StatefulWidget {
  const _SettingDialog({this.existing});

  final SourceSetting? existing;

  @override
  State<_SettingDialog> createState() => _SettingDialogState();
}

enum _SettingIssue { key, value }

class _SettingDialogState extends State<_SettingDialog> {
  late final _key = TextEditingController(text: widget.existing?.key ?? '');
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  _SettingIssue? _error;

  @override
  void dispose() {
    _key.dispose();
    _value.dispose();
    super.dispose();
  }

  void _save() {
    final key = _key.text.trim();
    final value = _value.text;
    if (key.isEmpty || key.length > 128 || key.contains('\x00')) {
      setState(() => _error = _SettingIssue.key);
      return;
    }
    if (value.length > 4096 || value.contains('\x00')) {
      setState(() => _error = _SettingIssue.value);
      return;
    }
    Navigator.pop(context, (key: key, value: value));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(
        widget.existing == null ? s.safeSettingsAdd : s.safeSettingsEdit,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _key,
            readOnly: widget.existing != null,
            decoration: InputDecoration(
              labelText: s.safeSettingsKey,
              hintText: s.safeSettingsKeyHint,
            ),
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: _value,
            maxLines: 3,
            minLines: 1,
            decoration: InputDecoration(
              labelText: s.safeSettingsValue,
              hintText: s.safeSettingsValueHint,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              _error == _SettingIssue.key
                  ? s.safeSettingsKeyProblem
                  : s.safeSettingsValueProblem,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _save, child: Text(s.save)),
      ],
    );
  }
}
