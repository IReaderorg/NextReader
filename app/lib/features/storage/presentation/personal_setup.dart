part of 'personal_panel.dart';

class _PersonalSetup extends StatefulWidget {
  const _PersonalSetup({
    super.key,
    required this.session,
    required this.state,
    required this.config,
    required this.enabled,
    required this.act,
  });
  final int session;
  final PersonalSyncState state;
  final SyncConfig config;
  final bool enabled;
  final Future<void> Function(
    Future<PersonalSyncState?> Function(PersonalSyncStore),
  )
  act;

  @override
  State<_PersonalSetup> createState() => _PersonalSetupState();
}

class _PersonalSetupState extends State<_PersonalSetup> {
  late final _url = TextEditingController(text: widget.state.supabaseUrl);
  final _key = TextEditingController();
  bool _mask = true;
  String? _keyProject;

  bool get _dirty =>
      _url.text.trim() != widget.state.supabaseUrl || _key.text.isNotEmpty;

  bool _current(_PersonalSetup start) =>
      mounted &&
      widget.session == start.session &&
      widget.state.revision == start.state.revision &&
      !personalSyncHidden(context);

  Future<void> _discard() async {
    final s = context.l10n;
    if (!await _confirm(s.personalDatabase, s.providerDiscard, s.reset)) return;
    setState(() {
      _url.text = widget.state.supabaseUrl;
      _key.clear();
      _keyProject = null;
      _mask = true;
    });
  }

  @override
  void didUpdateWidget(_PersonalSetup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session) _mask = true;
  }

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<bool> _confirm(String title, String detail, String action) async {
    final start = widget;
    return await confirmReaderAction(context, title, detail, action: action) &&
        mounted &&
        _current(start) &&
        ModalRoute.isCurrentOf(context) == true &&
        widget.enabled;
  }

  Future<void> _test() async {
    final start = widget;
    final s = context.l10n;
    final state = widget.state;
    final url = _url.text.trim();
    final key = _key.text;
    if (url.isEmpty ||
        key.isNotEmpty && _keyProject != url ||
        key.isEmpty && url != state.supabaseUrl) {
      notify(context, s.cloudConfigError);
      return;
    }
    if (!await _confirm(s.test, s.personalTestHint(url), s.test) || !mounted) {
      return;
    }
    await widget.act((store) async {
      await store.probe(state.revision, url, key.isEmpty ? null : key);
      if (mounted && _current(start)) notify(context, s.personalReachable);
      return null;
    });
  }

  Future<void> _save({bool importing = false}) async {
    final start = widget;
    final s = context.l10n;
    final state = widget.state;
    final url = _url.text.trim();
    final key = _key.text;
    String? config;
    if (importing) {
      final result = await showInputPrompt(
        context,
        title: s.cloudImportConfig,
        hint: s.cloudImportHint,
        fields: [PromptField('personal-import', s.cloudConfigInput, lines: 5)],
        action: s.continueAction,
      );
      if (!_current(start) || result == null || !widget.enabled) return;
      config = result.single;
    } else if (url.isEmpty ||
        key.isNotEmpty && _keyProject != url ||
        key.isEmpty && url != state.supabaseUrl) {
      notify(context, s.cloudConfigError);
      return;
    }
    if (state.provider != PersonalProvider.disabled ||
        state.supabaseUrl.isNotEmpty) {
      if (!await _confirm(
            s.cloudSaveProject,
            [if (!importing) url, s.personalChange].join('\n\n'),
            s.save,
          ) ||
          !mounted) {
        return;
      }
    }
    await widget.act((store) async {
      final next = config == null && key.isEmpty
          ? await store.activate(state.revision, PersonalProvider.supabase)
          : await store.save(
              state.revision,
              url: url,
              key: key,
              config: config,
            );
      if (mounted && _current(start)) {
        _key.clear();
        _keyProject = null;
        _url.text = next.supabaseUrl;
        setState(() => _mask = true);
        notify(context, s.cloudSettingsSaved);
      }
      return next;
    });
  }

  Future<void> _export() async {
    final start = widget;
    final s = context.l10n;
    final state = widget.state;
    if (!await _confirm(
          s.cloudExportConfig,
          [state.supabaseUrl, s.personalShare].join('\n\n'),
          s.continueAction,
        ) ||
        !mounted) {
      return;
    }
    await widget.act((store) async {
      final output = await store.export(state.revision);
      if (!mounted ||
          !_current(start) ||
          ModalRoute.isCurrentOf(context) != true) {
        return null;
      }
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(s.cloudExportConfig),
          content: SelectableText(
            state.supabaseUrl,
            textDirection: TextDirection.ltr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(s.cancel),
            ),
            TextButton(
              onPressed: () {
                if (!_current(start) || ModalRoute.isCurrentOf(ctx) != true) {
                  return;
                }
                Navigator.pop(ctx);
                unawaited(copyText(context, output));
              },
              child: Text(s.copy),
            ),
            if (canShareText)
              FilledButton(
                onPressed: () async {
                  if (!_current(start) || ModalRoute.isCurrentOf(ctx) != true) {
                    return;
                  }
                  final result = await shareText(output);
                  if (ctx.mounted && ModalRoute.isCurrentOf(ctx) == true) {
                    Navigator.pop(ctx);
                  }
                  if (mounted && result == TextShareResult.unavailable) {
                    notify(context, s.statsShareUnavailable);
                  }
                },
                child: Text(s.share),
              ),
          ],
        ),
      );
      return null;
    });
  }

  Future<void> _signIn() async {
    final start = widget;
    final state = widget.state;
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.signIn,
      hint: state.supabaseUrl,
      fields: [
        PromptField(
          'personal-email',
          s.communityEmail,
          keyboardType: TextInputType.emailAddress,
        ),
        PromptField('personal-password', s.password, secret: true),
      ],
      action: s.signIn,
    );
    if (result == null) return;
    if (!_current(start) || !widget.enabled || _dirty) {
      result.clear();
      return;
    }
    await widget.act((store) async {
      final pending = store.signIn(state, result.first, result.last);
      result.clear();
      return pending;
    });
  }

  Future<void> _link(String url) async {
    final state = widget.state;
    final s = context.l10n;
    if (!await _confirm(
          s.personalLink,
          [s.personalLinkHint(url), s.personalChange].join('\n\n'),
          s.continueAction,
        ) ||
        !mounted) {
      return;
    }
    await widget.act((store) => store.link(state.revision, url));
  }

  Future<void> _choose(PersonalProvider provider) async {
    final state = widget.state;
    final s = context.l10n;
    final drive = provider == PersonalProvider.drive;
    final title = drive ? s.providersDrive : s.providersDav;
    final destination = drive ? s.personalDrive : state.webDavUrl;
    if (!await _confirm(
          title,
          [destination, s.personalChange].join('\n\n'),
          s.continueAction,
        ) ||
        !mounted) {
      return;
    }
    await widget.act((store) => store.activate(state.revision, provider));
  }

  Future<void> _configureDav() async {
    final start = widget;
    final s = context.l10n;
    final state = widget.state;
    final folder = await showInputPrompt(
      context,
      title: s.providersDav,
      hint: s.personalDav,
      action: s.continueAction,
      fields: [
        PromptField(
          'sync-dav-address',
          s.davFolder,
          keyboardType: TextInputType.url,
        ),
      ],
    );
    if (!_current(start) || folder == null || !widget.enabled) return;
    await widget.act((store) async {
      final destination = await store.davDestination(folder.single.trim());
      if (!mounted || !_current(start)) return null;
      final input = await showInputPrompt(
        context,
        title: s.providersDav,
        hint: [destination, s.personalDav, s.personalChange].join('\n\n'),
        action: s.save,
        fields: [
          PromptField('sync-dav-username', s.davUser),
          PromptField('sync-dav-password', s.davPassword, secret: true),
        ],
      );
      if (input == null) return null;
      if (!_current(start)) {
        input.clear();
        return null;
      }
      final next = store.configureDav(
        state.revision,
        destination,
        input.first,
        input.last,
      );
      input.clear();
      return next;
    });
  }

  Future<void> _disconnect({required bool clear}) async {
    final s = context.l10n;
    final state = widget.state;
    final label = clear ? s.remove : s.signOut;
    if (!await _confirm(label, s.personalForget, label) || !mounted) return;
    await widget.act((store) => store.disconnect(state.revision, clear: clear));
  }

  Widget _database(AppStrings s, PersonalSyncState state) {
    final enabled = widget.enabled;
    final saved = enabled && !_dirty;
    final keyMatches = _key.text.isEmpty || _keyProject == _url.text.trim();
    final active = state.provider == PersonalProvider.supabase;
    return ExpansionTile(
      initiallyExpanded:
          !state.connected &&
          (active || state.provider == PersonalProvider.disabled),
      leading: const Icon(Icons.storage_outlined),
      title: Text(s.personalDatabase),
      subtitle: state.supabaseUrl.isEmpty
          ? null
          : Text(state.supabaseUrl, textDirection: TextDirection.ltr),
      childrenPadding: const EdgeInsets.all(Space.md),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            OutlinedButton.icon(
              onPressed: !enabled
                  ? null
                  : () => widget.act((store) async {
                      final sql = await store.setupSql();
                      if (mounted) await copyText(context, sql);
                      return null;
                    }),
              icon: const Icon(Icons.copy_rounded),
              label: Text(s.personalCopySql),
            ),
            if (state.supabaseUrl.isNotEmpty)
              OutlinedButton.icon(
                onPressed: saved ? _export : null,
                icon: const Icon(Icons.share_outlined),
                label: Text(s.share),
              ),
            OutlinedButton.icon(
              onPressed: saved ? () => _save(importing: true) : null,
              icon: const Icon(Icons.file_download_outlined),
              label: Text(s.importAction),
            ),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(s.syncSetupGuide),
          children: [
            Text(s.personalGuide),
            const SizedBox(height: Space.sm),
            Text(s.personalRls),
          ],
        ),
        const SizedBox(height: Space.md),
        TextField(
          controller: _url,
          onChanged: (_) => setState(() => _mask = true),
          enabled: enabled,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: s.cloudProjectUrl),
        ),
        const SizedBox(height: Space.md),
        TextField(
          controller: _key,
          enableIMEPersonalizedLearning: false,
          onChanged: (value) => setState(() {
            if (value.isEmpty) {
              _keyProject = null;
            } else {
              _keyProject ??= _url.text.trim();
            }
          }),
          enabled: enabled,
          obscureText: _mask,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: s.cloudAnonKey,
            errorText: keyMatches ? null : s.cloudConfigError,
            errorMaxLines: 5,
            helperText:
                state.supabaseUrl.isNotEmpty &&
                    state.supabaseUrl == _url.text.trim() &&
                    _key.text.isEmpty
                ? s.syncConfigKeepKey
                : null,
            helperMaxLines: 3,
            suffixIcon: IconButton(
              tooltip: _mask ? s.cloudShowKey : s.cloudHideKey,
              onPressed: enabled ? () => setState(() => _mask = !_mask) : null,
              icon: Icon(
                _mask
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            OutlinedButton.icon(
              onPressed: enabled && keyMatches ? _test : null,
              icon: const Icon(Icons.science_outlined),
              label: Text(s.test),
            ),
            FilledButton.icon(
              onPressed: enabled && keyMatches ? () => _save() : null,
              icon: const Icon(Icons.save_outlined),
              label: Text(s.cloudSaveProject),
            ),
            if (active && !state.connected)
              FilledButton.tonal(
                onPressed: saved ? _signIn : null,
                child: Text(s.signIn),
              ),
            if (widget.config.authUrl case final url?
                when !widget.config.requiresReview)
              TextButton(
                onPressed: saved ? () => _link(url) : null,
                child: Text(s.personalLink),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final state = widget.state;
    final enabled = widget.enabled && !_dirty;
    return SettingsGroup(
      children: [
        _database(s, state),
        if (_dirty)
          Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.libraryCareProjectDraft),
                TextButton(
                  onPressed: widget.enabled ? _discard : null,
                  child: Text(s.reset),
                ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(Icons.add_to_drive_outlined),
          title: Text(s.providersDrive),
          subtitle: Text(s.providersDriveHint),
          onTap: enabled ? () => _choose(PersonalProvider.drive) : null,
          trailing: state.provider == PersonalProvider.drive
              ? const Icon(Icons.check_circle_outline)
              : const Icon(Icons.chevron_right),
        ),
        if (!kIsWeb)
          ListTile(
            leading: const Icon(Icons.cloud_outlined),
            title: Text(s.providersDav),
            subtitle: Text(
              state.webDavUrl.isEmpty ? s.providersDavHint : state.webDavUrl,
            ),
            onTap: !enabled
                ? null
                : state.webDavUrl.isEmpty
                ? _configureDav
                : () => _choose(PersonalProvider.webDav),
            trailing: IconButton(
              onPressed: enabled ? _configureDav : null,
              tooltip: s.providersOpenDav,
              icon: const Icon(Icons.settings_outlined),
            ),
          ),
        if (state.provider != PersonalProvider.disabled)
          Wrap(
            spacing: Space.sm,
            children: [
              if (state.connected &&
                  state.provider == PersonalProvider.supabase)
                TextButton(
                  onPressed: enabled ? () => _disconnect(clear: false) : null,
                  child: Text(s.signOut),
                ),
              TextButton(
                onPressed: enabled ? () => _disconnect(clear: true) : null,
                child: Text(s.remove),
              ),
            ],
          ),
      ],
    );
  }
}
