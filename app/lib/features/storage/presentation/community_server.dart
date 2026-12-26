import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/sync_config.dart';

/// The Supabase account and public key are separate from the Worker and
/// personal sync destinations. A probe never stores the draft.
class CommunityServerEditor extends StatefulWidget {
  const CommunityServerEditor({
    super.key,
    required this.store,
    required this.config,
    required this.enabled,
    required this.onBusy,
    required this.onSaved,
    required this.reload,
    this.confirm,
  });

  final SyncConfigStore store;
  final SyncConfig config;
  final bool enabled;
  final ValueChanged<bool> onBusy;
  final ValueChanged<SyncConfig> onSaved;
  final Future<void> Function() reload;
  final Future<bool> Function(BuildContext, String, String, String)? confirm;

  @override
  State<CommunityServerEditor> createState() => _CommunityServerEditorState();
}

class _CommunityServerEditorState extends State<CommunityServerEditor>
    with AutomaticKeepAliveClientMixin {
  late final _url = TextEditingController(text: widget.config.singleUrl);
  final _key = TextEditingController();
  bool _mask = true;
  bool _busy = false;
  bool _keyCleared = false;

  @override
  void didUpdateWidget(CommunityServerEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.config;
    final next = widget.config;
    if (!identical(oldWidget.store, widget.store) ||
        old.singleUrl != next.singleUrl ||
        old.authUrl != next.authUrl ||
        old.readingUrl != next.readingUrl ||
        old.libraryUrl != next.libraryUrl ||
        old.requiresReview != next.requiresReview ||
        old.hasSingleKey != next.hasSingleKey) {
      _url.text = next.singleUrl;
      _key.clear();
      _keyCleared = false;
      _mask = true;
    }
  }

  void _addressChanged(String value) {
    // Never let a key typed for one destination follow a pasted address.
    setState(() {
      if (_key.text.isNotEmpty) {
        _key.clear();
        _keyCleared = true;
      }
      _mask = true;
    });
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<bool> _confirm(String title, String detail, String action) =>
      widget.confirm?.call(context, title, detail, action) ??
      confirmReaderAction(context, title, detail, action: action);

  Future<void> _act({bool test = false, bool restore = false}) async {
    if (_busy || !widget.enabled) return;
    final config = widget.config;
    final store = widget.store;
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool current() =>
        mounted &&
        widget.config == config &&
        identical(widget.store, store) &&
        identical(SecurityScope.maybeOf(context), security) &&
        identical(ReadingScope.maybeOf(context), reading) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        (!test || reading?.incognito != true) &&
        ModalRoute.isCurrentOf(context) == true;
    if (!current()) return;
    final url = _url.text.trim();
    final key = _key.text;
    final probeUrl = url.isEmpty && key.isEmpty ? config.authUrl ?? '' : url;
    FocusScope.of(context).unfocus();
    if (!restore && _keyCleared && key.isEmpty && url != config.singleUrl) {
      notify(context, s.libraryCareKeyCleared);
      return;
    }
    if (test) {
      if (store is! SyncConfigTester) return;
      if (probeUrl.isEmpty ||
          probeUrl.contains(RegExp(r'[@?#\\\s]')) ||
          key.isEmpty &&
              (config.requiresReview || probeUrl != config.authUrl)) {
        notify(
          context,
          config.requiresReview ? s.syncConfigReview : s.cloudConfigError,
        );
        return;
      }
      if (!await _confirm(s.test, s.communityServerProbe(probeUrl), s.test)) {
        return;
      }
    } else if (restore) {
      final Object capability = store;
      if (capability is! SyncDefaultsRestorer ||
          !capability.canRestoreDefaults) {
        return;
      }
      if (!await _confirm(
        s.personalRestore,
        s.personalRestoreConfirm,
        s.personalRestore,
      )) {
        return;
      }
    } else if (config.hasOverrides &&
        !await _confirm(
          s.cloudSaveProject,
          s.syncConfigReplace,
          s.cloudSaveProject,
        )) {
      return;
    }
    if (!current() ||
        !widget.enabled ||
        _busy ||
        url != _url.text.trim() ||
        key != _key.text) {
      return;
    }
    final busy = widget.onBusy;
    _busy = true;
    busy(true);
    try {
      if (test) {
        await (store as SyncConfigTester).probe(
          config.revision,
          probeUrl,
          anonKey: key.isEmpty ? null : key,
        );
        if (mounted && current()) {
          notify(context, context.l10n.communityServerReached);
        }
        return;
      }
      final saved = restore
          ? await (store as SyncDefaultsRestorer).restoreDefaults(
              config.revision,
            )
          : await store.project(
              config.revision,
              url,
              anonKey: key.isEmpty ? null : key,
            );
      if (!mounted ||
          !identical(widget.store, store) ||
          widget.config != config) {
        return;
      }
      _url.text = saved.singleUrl;
      _key.clear();
      setState(() {
        _mask = true;
        _keyCleared = false;
      });
      AppServicesScope.maybeOf(context)?.invalidateSupabaseCaches();
      widget.onSaved(saved);
      if (mounted && current()) {
        notify(context, context.l10n.cloudSettingsSaved);
      }
    } catch (error) {
      if (!mounted || !current()) return;
      final labels = context.l10n;
      if (error is SyncConfigFailure && error.issue == SyncConfigIssue.stale) {
        if (await _confirm(
              labels.cloudTitle,
              labels.syncConfigStale,
              labels.refresh,
            ) &&
            current()) {
          await widget.reload();
        }
      } else {
        notify(context, switch (error) {
          SyncProbeUnavailable() => labels.communityServerUnavailable,
          SyncConfigFailure(issue: SyncConfigIssue.review) =>
            labels.syncConfigReview,
          SyncConfigFailure(
            issue: SyncConfigIssue.invalid || SyncConfigIssue.unconfigured,
          ) =>
            labels.cloudConfigError,
          _ => labels.cloudStorage,
        });
      }
    } finally {
      _busy = false;
      busy(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = context.l10n;
    final config = widget.config;
    final sameAddress = _url.text.trim() == config.singleUrl;
    final enabled =
        widget.enabled &&
        !_busy &&
        SecurityScope.maybeOf(context)?.sealed != true;
    final testAllowed =
        enabled && ReadingScope.maybeOf(context)?.incognito != true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
          enabled: enabled,
          controller: _url,
          onChanged: _addressChanged,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.link_rounded),
            labelText: config.hasOverrides
                ? s.syncConfigSingleUrl
                : s.cloudProjectUrl,
          ),
        ),
        const SizedBox(height: Space.md),
        TextField(
          key: const ValueKey('sync-project-key'),
          enabled: enabled,
          controller: _key,
          onChanged: (_) {
            if (_keyCleared) setState(() => _keyCleared = false);
          },
          textDirection: TextDirection.ltr,
          obscureText: _mask || !enabled,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.key_rounded),
            labelText: s.cloudAnonKey,
            helperText: _keyCleared && !sameAddress
                ? s.libraryCareKeyCleared
                : sameAddress && config.hasSingleKey && !config.requiresReview
                ? s.syncConfigKeepKey
                : null,
            helperMaxLines: 5,
            suffixIcon: IconButton(
              tooltip: _mask ? s.cloudShowKey : s.cloudHideKey,
              icon: Icon(
                _mask
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: enabled ? () => setState(() => _mask = !_mask) : null,
            ),
          ),
        ),
        const SizedBox(height: Space.md),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            if (widget.store is SyncConfigTester)
              FilledButton.tonalIcon(
                key: const ValueKey('sync-project-test'),
                onPressed: testAllowed ? () => _act(test: true) : null,
                icon: const Icon(Icons.network_check_rounded),
                label: Text(s.test),
              ),
            FilledButton(
              onPressed: enabled ? () => _act() : null,
              child: Text(s.cloudSaveProject),
            ),
            if (widget.store case final SyncDefaultsRestorer restorer
                when restorer.canRestoreDefaults)
              OutlinedButton.icon(
                onPressed: enabled ? () => _act(restore: true) : null,
                icon: const Icon(Icons.cloud_outlined),
                label: Text(s.personalRestore),
              ),
          ],
        ),
      ],
    );
  }
}
