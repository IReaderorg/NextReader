import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../security/security_controller.dart';
import '../../storage/presentation/community_server.dart';
import '../../storage/storage_scope.dart';
import '../domain/shared_translation.dart';

String sharingError(AppStrings s, Object? error) => switch (error) {
  SharingFailure(issue: SharingIssue.unconfigured) => s.sharingMissing,
  SharingFailure(issue: SharingIssue.changed) => s.sharingChanged,
  SharingFailure(issue: SharingIssue.exists) => s.sharingExists,
  SharingFailure(issue: SharingIssue.denied) => s.sharingDenied,
  SharingFailure(issue: SharingIssue.invalid) => s.sharingInvalid,
  SharingFailure(issue: SharingIssue.partial) => s.sharingPartial,
  _ => s.sharingUnavailable,
};

class CommunityTranslationSettings extends StatelessWidget {
  const CommunityTranslationSettings({
    super.key,
    required this.repository,
    required this.reading,
    this.store,
  });

  final SyncConfigStore? store;
  final SharedTranslations repository;
  final ReadingPreferences reading;

  @override
  Widget build(BuildContext context) {
    final project =
        store ??
        AppServicesScope.maybeOf(context)?.syncConfig ??
        syncConfigStore;
    // Keep an editor across ordinary rebuilds, never across account owners.
    return _SharingEditor(
      key: ValueKey((
        ObjectKey(project),
        ObjectKey(repository),
        ObjectKey(reading),
        ObjectKey(SecurityScope.maybeOf(context)),
      )),
      store: project,
      repository: repository,
      reading: reading,
    );
  }
}

class _SharingEditor extends StatefulWidget {
  const _SharingEditor({
    required super.key,
    required this.store,
    required this.repository,
    required this.reading,
  });

  final SyncConfigStore store;
  final SharedTranslations repository;
  final ReadingPreferences reading;

  @override
  State<_SharingEditor> createState() => _SharingEditorState();
}

class _SharingEditorState extends State<_SharingEditor> {
  late SharingOptions _options = widget.reading.sharedTranslation;
  late final _name = TextEditingController(text: _options.contributor);
  late final _language = TextEditingController(text: _options.language);
  late bool _first = _options.askCommunityFirst;
  late bool _offer = _options.offerContribution;
  late bool _automatic = _options.autoShare;
  late bool _aiOnly = _options.aiOnly;
  late bool _badge = _options.showContributorBadge;
  late bool _mature = _options.showMature;
  late double _rating = _options.minimumRating;
  Future<String>? _endpoint;
  SyncConfig? _config;
  bool _configFailed = false;
  int _projectRequest = 0;
  int _privacyRevision = 0;
  int? _session;
  bool _sealed = false;
  late bool _private;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _private = widget.reading.incognito;
    widget.reading.addListener(_privacyChanged);
    _loadProject();
  }

  void _privacyChanged() {
    if (_private == widget.reading.incognito) return;
    setState(() {
      _private = widget.reading.incognito;
      _privacyRevision++;
      _online = null;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final sealed = owner?.sealed == true;
    if (_session != owner?.coverSession || _sealed != sealed) {
      _session = owner?.coverSession;
      _sealed = sealed;
      _privacyRevision++;
      _online = null;
    }
  }

  Future<void> _loadProject() async {
    final request = ++_projectRequest;
    try {
      final config = await widget.store.load();
      if (!mounted || request != _projectRequest) return;
      _saved(config);
    } catch (_) {
      if (!mounted || request != _projectRequest) return;
      setState(() {
        _configFailed = true;
        _online = null;
      });
    }
  }

  Future<void> _retryProject() async {
    if (_busy || _retrying) return;
    setState(() => _retrying = true);
    try {
      await _loadProject();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  void _saved(SyncConfig config) {
    setState(() {
      _projectRequest++;
      _configFailed = false;
      _config = config;
      _online = null;
      _endpoint = null;
    });
  }

  bool _busy = false;
  String? _online;
  bool _confirming = false;
  bool get _dirty =>
      _name.text != _options.contributor ||
      _language.text != _options.language ||
      _first != _options.askCommunityFirst ||
      _offer != _options.offerContribution ||
      _automatic != _options.autoShare ||
      _aiOnly != _options.aiOnly ||
      _badge != _options.showContributorBadge ||
      _mature != _options.showMature ||
      _rating != _options.minimumRating;

  Future<void> _leave() async {
    if (_busy || _confirming || !_dirty) return;
    _confirming = true;
    final s = context.l10n;
    final privacy = _privacyRevision;
    try {
      final discard = await confirmReaderAction(
        context,
        s.sharingTitle,
        s.providerDiscard,
        action: s.readerLeaveUnsaved,
      );
      if (mounted &&
          discard &&
          !_busy &&
          privacy == _privacyRevision &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } finally {
      _confirming = false;
    }
  }

  @override
  void dispose() {
    widget.reading.removeListener(_privacyChanged);
    _name.dispose();
    _language.dispose();
    super.dispose();
  }

  Future<void> _health(String url) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final endpoint = _endpoint;
    final request = _projectRequest;
    final privacy = _privacyRevision;
    final repository = widget.repository;
    bool allowed() =>
        mounted &&
        request == _projectRequest &&
        privacy == _privacyRevision &&
        !_retrying &&
        identical(endpoint, _endpoint) &&
        identical(repository, widget.repository) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        ModalRoute.isCurrentOf(context) == true &&
        !widget.reading.incognito &&
        security?.sealed != true &&
        session == security?.coverSession;
    if (_busy || !allowed()) return;
    final s = context.l10n;
    if (!await confirmReaderAction(
          context,
          s.sharingHealth,
          s.sharingHealthHint(url),
          action: s.sharingHealth,
        ) ||
        _busy ||
        !allowed()) {
      return;
    }
    setState(() {
      _busy = true;
      _online = null;
    });
    try {
      await repository.health(url);
      if (allowed()) setState(() => _online = url);
    } catch (error) {
      if (mounted && allowed()) {
        notify(context, sharingError(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy || _confirming || ModalRoute.isCurrentOf(context) != true) return;
    final owner = SecurityScope.maybeOf(context);
    if (owner?.sealed == true ||
        (widget.reading.incognito && _automatic && !_options.autoShare) ||
        (owner?.session.adultLocked == true &&
            _mature &&
            !_options.showMature)) {
      notify(context, context.l10n.sharingChanged);
      return;
    }
    if (!identical(widget.reading.sharedTranslation, _options)) {
      notify(context, context.l10n.sharingChanged);
      return;
    }
    final route = ModalRoute.of(context)!;
    final privacy = _privacyRevision;
    final reading = widget.reading;
    setState(() => _busy = true);
    try {
      final options = SharingOptions(
        contributor: _name.text.trim(),
        language: _language.text.trim(),
        askCommunityFirst: _first,
        minimumRating: _rating,
        offerContribution: _offer,
        aiOnly: _aiOnly,
        autoShare: _automatic && _name.text.trim().isNotEmpty,
        showContributorBadge: _badge,
        showMature: _mature,
      );
      await reading.saveSharing(options);
      if (!mounted || !identical(reading.sharedTranslation, options)) return;
      _options = options;
      if (privacy == _privacyRevision && route.isCurrent) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted && privacy == _privacyRevision && route.isCurrent) {
        notify(context, context.l10n.readingRuleStorage);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final security = SecurityScope.maybeOf(context);
    final locked = security?.session.adultLocked == true;
    final blocked =
        _busy || widget.reading.incognito || security?.sealed == true;

    Widget panel(
      IconData icon,
      String title,
      List<Widget> children,
      Color color,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: Space.lg),
      child: Material(
        color: color,
        borderRadius: Space.card,
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, color: colors.primary),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.md),
              ...children,
            ],
          ),
        ),
      ),
    );
    final page = Scaffold(
      appBar: AppBar(title: Text(s.sharingTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                panel(Icons.dns_outlined, s.communityServerTitle, [
                  Text(s.communityServerScope),
                  const SizedBox(height: Space.md),
                  if (_configFailed)
                    OutlinedButton(
                      onPressed: _busy || _retrying ? null : _retryProject,
                      child: Text(s.retry),
                    ),
                  if (_config case final config?)
                    CommunityServerEditor(
                      key: const ValueKey('translation-community-project'),
                      store: widget.store,
                      config: config,
                      enabled: !_busy && !_configFailed,
                      onBusy: (busy) {
                        if (mounted) setState(() => _busy = busy);
                      },
                      onSaved: _saved,
                      reload: _loadProject,
                    )
                  else if (!_configFailed)
                    const LinearProgressIndicator(),
                ], colors.primaryContainer.withValues(alpha: .42)),
                panel(
                  Icons.person_outline_rounded,
                  s.sharingContributorSettings,
                  [
                    TextField(
                      controller: _name,
                      maxLength: 48,
                      enabled: !_busy,
                      onChanged: (value) => setState(() {
                        if (value.trim().isEmpty) _automatic = false;
                      }),
                      decoration: InputDecoration(
                        labelText: s.sharingName,
                        prefixIcon: const Icon(Icons.person_outline),
                        helperText: s.sharingNameHint,
                        helperMaxLines: 4,
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.sharingOffer),
                      subtitle: Text(s.sharingOfferHint),
                      value: _offer,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _offer = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.autoShareSetting),
                      subtitle: Text(s.autoShareSettingHint),
                      value: _automatic,
                      onChanged: blocked || _name.text.trim().isEmpty
                          ? null
                          : (value) => setState(() => _automatic = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.autoShareAiOnly),
                      value: _aiOnly,
                      onChanged: _busy || (!_offer && !_automatic)
                          ? null
                          : (value) => setState(() => _aiOnly = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.sharingFirst),
                      subtitle: Text(s.sharingFirstHint),
                      value: _first,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _first = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.sharingBadge),
                      subtitle: Text(s.sharingBadgeHint),
                      value: _badge,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _badge = value),
                    ),
                  ],
                  colors.secondaryContainer.withValues(alpha: .48),
                ),
                if (_config != null || _configFailed)
                  Builder(
                    builder: (context) => FutureBuilder<String>(
                      future: _endpoint ??= widget.repository.endpoint(),
                      builder: (context, result) {
                        final url = result.data;
                        final loading =
                            result.connectionState != ConnectionState.done;
                        final connected =
                            result.hasData && result.data == _online;
                        return Material(
                          color: colors.primaryContainer,
                          borderRadius: Space.card,
                          child: ExpansionTile(
                            leading: Icon(
                              connected
                                  ? Icons.cloud_done_outlined
                                  : Icons.cloud_outlined,
                            ),
                            title: Text(s.sharingWorker),
                            subtitle: Text(
                              result.connectionState != ConnectionState.done
                                  ? s.loading
                                  : connected
                                  ? s.sharingConnected
                                  : result.hasData
                                  ? s.sharingConfigured
                                  : sharingError(s, result.error),
                            ),
                            childrenPadding: const EdgeInsets.all(Space.lg),
                            children: [
                              Text(s.sharingWorkerDetails),
                              const SizedBox(height: Space.md),
                              Text(s.sharingWorkerHint),
                              const SizedBox(height: Space.md),
                              if (loading)
                                const LinearProgressIndicator()
                              else if (url == null)
                                Text(sharingError(s, result.error))
                              else
                                SelectableText(
                                  url,
                                  textDirection: TextDirection.ltr,
                                ),
                              const SizedBox(height: Space.md),
                              FilledButton.tonalIcon(
                                onPressed: blocked || loading || _retrying
                                    ? null
                                    : url == null
                                    ? () => setState(
                                        () => _endpoint = widget.repository
                                            .endpoint(),
                                      )
                                    : () => _health(url),
                                icon: const Icon(Icons.network_check_rounded),
                                label: Text(
                                  url == null ? s.retry : s.sharingHealth,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: Space.lg),
                panel(Icons.language_rounded, s.sharingContent, [
                  TextField(
                    controller: _language,
                    onChanged: (_) => setState(() {}),
                    maxLength: 12,
                    enabled: !_busy,
                    decoration: InputDecoration(
                      labelText: s.sharingPreferredLanguage,
                      helperText: s.sharingLanguage,
                      helperMaxLines: 3,
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sharingMature),
                    subtitle: Text(
                      locked ? s.sharingLocked : s.sharingMatureHint,
                    ),
                    value: !locked && _mature,
                    onChanged: _busy || locked
                        ? null
                        : (value) => setState(() => _mature = value),
                  ),
                  const Divider(),
                  Text(s.sharingRating(_rating.toStringAsFixed(1))),
                  Slider(
                    value: _rating,
                    max: 5,
                    divisions: 10,
                    label: _rating.toStringAsFixed(1),
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _rating = value),
                  ),
                ], colors.secondaryContainer.withValues(alpha: .48)),
                Material(
                  color: colors.primaryContainer.withValues(alpha: .42),
                  borderRadius: Space.card,
                  child: ExpansionTile(
                    leading: const Icon(Icons.storage_rounded),
                    title: Text(s.sharingSchema),
                    childrenPadding: const EdgeInsets.all(Space.lg),
                    children: [Text(s.sharingSchemaHint)],
                  ),
                ),
                const SizedBox(height: Space.lg),
                FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(s.save),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: page,
    );
  }
}
