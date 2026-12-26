part of 'audio_studio_page.dart';

class _CloudModels extends StatelessWidget {
  const _CloudModels({
    required this.profiles,
    required this.editable,
    required this.edit,
    required this.select,
    required this.remove,
  });

  final SpeechProfiles profiles;
  final bool editable;
  final Future<void> Function(AudioEngineProfile) edit;
  final Future<void> Function(AudioEngineProfile?) select;
  final Future<void> Function(AudioEngineProfile) remove;

  bool Function() _selectionSession(BuildContext context) {
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    return () {
      if (!context.mounted ||
          route?.isCurrent != true ||
          owner?.sealed == true ||
          owner?.coverSession != session) {
        return false;
      }
      final panel = context.widget;
      return panel is _CloudModels &&
          panel.editable &&
          identical(panel.profiles, profiles);
    };
  }

  Future<void> _configure(BuildContext context, String name) async {
    final current = _selectionSession(context);
    if (!current()) return;
    final s = context.l10n;
    if (!await confirmReaderAction(
          context,
          name,
          s.studioPluginSetup,
          action: s.studioSetup,
        ) ||
        !current()) {
      return;
    }
    await edit(
      AudioEngineProfile(
        id: '',
        name: name,
        server: const SpeechServer(kind: ServerKind.gradio, address: ''),
      ),
    );
  }

  Future<void> _choose(
    BuildContext context,
    List<AudioEngineProfile> choices,
  ) async {
    final current = _selectionSession(context);
    if (!current()) return;
    final s = context.l10n;
    final result = await chooseVoiceProfile(
      context,
      title: s.studioUseModel,
      choices: choices,
      active: profiles.active,
    );
    final chosen = result?.profile;
    if (chosen == null ||
        !current() ||
        !choices.any((profile) => identical(profile, chosen))) {
      return;
    }
    if (chosen.id.isEmpty) {
      await edit(chosen);
    } else {
      await select(chosen);
    }
  }

  String _origin(AudioEngineProfile profile) {
    final uri = Uri.tryParse(profile.server.address);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      return '';
    }
    return uri.origin;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final installed = PluginScope.enabledOf(context)
        .where((plugin) => plugin.speech != null)
        .toList(growable: false);
    final configs = profiles.items
        .where((p) => p.server.kind == ServerKind.gradio)
        .toList();
    final online = profiles.active?.server.kind == ServerKind.gradio;
    final choices = [
      ...configs,
      if (!configs.any(
        (p) =>
            _origin(p) == coquiStudioPreset.server.address &&
            p.server.apiName == coquiStudioPreset.server.apiName,
      ))
        coquiStudioPreset,
      for (final preset in [voxStudioPreset, inflectStudioPreset])
        if (!configs.any(
          (profile) =>
              _origin(profile) == preset.server.address &&
              profile.server.apiName == preset.server.apiName,
        ))
          preset,
    ];
    final templates = <(String, String, AudioEngineProfile?)>[
      (voxStudioPreset.name, s.studioVox, voxStudioPreset),
      (inflectStudioPreset.name, s.studioInflect, inflectStudioPreset),
      ('Fish Speech (Gradio)', s.studioManualServer, null),
      for (final preset in legacyStudioPresets)
        (preset.name, s.studioRetired, preset),
    ];
    final modelsFirst = choices.length > 6 || communityStudioPresets.length > 6;
    final models = SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text(s.studioGradio),
            secondary: const Icon(Icons.cloud_rounded),
            subtitle: Text(s.studioGradioHint),
            value: online,
            onChanged: editable
                ? (enabled) =>
                      enabled ? _choose(context, choices) : select(null)
                : null,
          ),
        ),
        VoiceProfileRows(
          choices: choices,
          active: profiles.active,
          row: (profile) => _model(context, profile!),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: Text(s.studioScope, style: theme.textTheme.bodySmall),
          ),
        ),
      ],
    );
    return SliverMainAxisGroup(
      slivers: [
        if (modelsFirst) models,
        SliverToBoxAdapter(
          child: Card(
            margin: EdgeInsets.zero,
            color: colors.secondaryContainer,
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.storefront_outlined,
                        color: colors.onSecondaryContainer,
                      ),
                      const SizedBox(width: Space.sm),
                      Expanded(
                        child: Text(
                          s.studioPlugins,
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      IconButton.filled(
                        tooltip: s.speechAddEngine,
                        onPressed: editable
                            ? () => edit(
                                const AudioEngineProfile(
                                  id: '',
                                  name: '',
                                  server: SpeechServer(
                                    kind: ServerKind.gradio,
                                    address: '',
                                    apiName: 'predict',
                                    parameters: '["{text}","{studio.speed}"]',
                                  ),
                                ),
                              )
                            : null,
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  Text(s.studioPluginHint),
                  if (installed.isNotEmpty)
                    PluginPresetPicker(
                      presets: installed,
                      onSelected: !editable
                          ? null
                          : (plugin) => edit(
                              AudioEngineProfile(
                                id: '',
                                name: plugin.name,
                                server: plugin.speech!,
                              ),
                            ),
                    ),
                  for (final (name, hint, preset) in templates)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.sm),
                      child: Material(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(12),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          dense: true,
                          title: Text(name, style: theme.textTheme.titleSmall),
                          subtitle: Text(hint),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: !editable
                              ? null
                              : () => preset == null
                                    ? _configure(context, name)
                                    : edit(preset),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: Space.md),
              SectionHeader(s.studioSpaceTemplates, icon: Icons.cloud_outlined),
              Text(s.studioSpaceHint, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        SliverSettingsGroup(
          itemCount: communityStudioPresets.length,
          itemBuilder: (_, index) {
            final preset = communityStudioPresets[index];
            return ListTile(
              title: Text(preset.name),
              subtitle: Text(_origin(preset), textDirection: TextDirection.ltr),
              trailing: const Icon(Icons.tune_rounded),
              onTap: editable ? () => edit(preset) : null,
            );
          },
        ),
        if (!modelsFirst) ...[
          const SliverToBoxAdapter(child: SizedBox(height: Space.md)),
          models,
        ],
      ],
    );
  }

  Widget _model(BuildContext context, AudioEngineProfile profile) {
    final s = context.l10n;
    final selected = profile.id.isNotEmpty && profile.id == profiles.activeId;
    final current = _selectionSession(context);
    return ListTile(
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
      ),
      title: Text(profile.name),
      subtitle: Text(
        [
          _origin(profile),
          if (profile.server.apiName.isNotEmpty) profile.server.apiName,
        ].join('\n'),
        textDirection: TextDirection.ltr,
      ),
      selected: selected,
      onTap: !editable
          ? null
          : () => profile.id.isEmpty ? edit(profile) : select(profile),
      trailing: profile.id.isEmpty
          ? const Icon(Icons.add_circle_outline)
          : PopupMenuButton<_ProfileAction>(
              tooltip: s.speechOptions,
              enabled: editable,
              onSelected: (action) async {
                if (!current()) return;
                switch (action) {
                  case _ProfileAction.edit:
                    await edit(profile);
                  case _ProfileAction.remove:
                    await remove(profile);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: _ProfileAction.edit, child: Text(s.edit)),
                PopupMenuItem(
                  value: _ProfileAction.remove,
                  child: Text(s.remove),
                ),
              ],
            ),
    );
  }
}
