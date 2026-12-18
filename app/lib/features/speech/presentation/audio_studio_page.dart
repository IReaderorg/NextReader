import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'server_picker.dart';

Future<void> showAudioStudio(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => const AudioStudioPage()),
);

/// Audio Studio for managing local/remote Neural TTS engines (Piper HTTP,
/// Kokoro / OpenAI-compatible, Coqui, Gradio), active engine selection, and
/// live synthesis testing.
class AudioStudioPage extends StatefulWidget {
  const AudioStudioPage({
    super.key,
    this.store,
    this.synthesis,
    this.onServerSelected,
  });

  final AudioStudioStore? store;
  final SpeechSynthesis? synthesis;
  final ValueChanged<SpeechServer?>? onServerSelected;

  @override
  State<AudioStudioPage> createState() => _AudioStudioPageState();
}

class _AudioStudioPageState extends State<AudioStudioPage> {
  late final AudioStudioStore _store = widget.store ?? audioStudioStore;
  late final SpeechSynthesis _synthesis = widget.synthesis ?? speechSynthesis;

  final _sample = TextEditingController(
    text: 'The lantern flickered once as the evening train left the station.',
  );

  List<AudioEngineProfile> _profiles = const [];
  String? _activeId;
  bool _loading = true;
  bool _testing = false;
  String? _testStatus;
  bool _testError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sample.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final profiles = await _store.loadProfiles();
    final active = await _store.activeProfileId();
    if (!mounted) return;
    setState(() {
      _profiles = profiles;
      _activeId = active;
      _loading = false;
    });
  }

  AudioEngineProfile? get _activeProfile => _activeId == null
      ? null
      : _profiles.where((p) => p.id == _activeId).firstOrNull;

  Future<void> _activate(AudioEngineProfile? profile) async {
    try {
      final server = profile?.toServer();
      await _store.setActiveProfileId(profile?.id);
      widget.onServerSelected?.call(server);
      if (!mounted) return;
      setState(() {
        _activeId = profile?.id;
        _testStatus = null;
      });
      notify(
        context,
        profile == null
            ? 'Switched to System Default voice.'
            : 'Selected ${profile.name}.',
      );
    } on FormatException catch (e) {
      if (mounted) notify(context, e.message);
    }
  }

  Future<void> _editProfile([AudioEngineProfile? existing]) async {
    final saved = await sheet<AudioEngineProfile>(
      context,
      _ProfileEditorSheet(existing: existing),
    );
    if (saved == null || !mounted) return;
    await _store.saveProfile(saved);
    await _load();
    if (mounted) notify(context, 'Saved ${saved.name}.');
  }

  Future<void> _deleteProfile(AudioEngineProfile profile) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Remove ${profile.name}?'),
        content: const Text(
          'This removes the saved engine profile from Audio Studio.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _store.deleteProfile(profile.id);
    if (_activeId == profile.id) {
      widget.onServerSelected?.call(null);
    }
    await _load();
    if (mounted) notify(context, 'Removed ${profile.name}.');
  }

  Future<void> _testActiveEngine() async {
    final profile = _activeProfile;
    if (profile == null) {
      setState(() {
        _testError = false;
        _testStatus = 'System Default uses your device or browser voices directly inside the Listening Player.';
      });
      return;
    }
    final passage = _sample.text.trim();
    if (passage.isEmpty) {
      setState(() {
        _testError = true;
        _testStatus = 'Enter a short sample sentence to test synthesis.';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testError = false;
      _testStatus = 'Connecting to ${profile.address}…';
    });
    try {
      final server = profile.toServer();
      final wav = await _synthesis.render(server, passage);
      final meta = WaveMetadata.parse(wav);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = false;
        _testStatus = meta == null
            ? 'Synthesized ${wav.length} bytes of WAV audio.'
            : 'OK · ${meta.sampleRate} Hz · ${meta.channels} ch · ${meta.bitsPerSample}-bit · ${meta.durationSeconds.toStringAsFixed(2)}s (${(meta.bytes / 1024).toStringAsFixed(1)} KB)';
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = true;
        _testStatus = e.message;
      });
    } on SynthesisFailure {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = true;
        _testStatus =
            'Synthesis failed. Verify the ${engineName(profile.kind)} server is running at ${profile.address} and returns 16-bit PCM WAV.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = _activeProfile;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Audio Studio'),
        actions: [
          IconButton(
            tooltip: 'Add neural TTS engine',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _editProfile(),
          ),
        ],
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
                      Card(
                        color: colors.primaryContainer.withValues(alpha: .42),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.graphic_eq_rounded,
                                  color: colors.onPrimary,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      active == null
                                          ? 'System Default'
                                          : active.name,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      active == null
                                          ? 'Device / Browser Web Speech voices'
                                          : '${engineName(active.kind)} · ${active.address}',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader('Voice engines'),
                      SettingsGroup(
                        children: [
                          ListTile(
                            leading: Icon(
                              active == null
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: active == null
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                            title: const Text('System Default'),
                            subtitle: const Text(
                              'Uses Android, Windows, or Browser speech voices offline.',
                            ),
                            onTap: () => _activate(null),
                          ),
                          for (final profile in _profiles)
                            ListTile(
                              leading: Icon(
                                _activeId == profile.id
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: _activeId == profile.id
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                              title: Text(profile.name),
                              subtitle: Text(
                                '${engineName(profile.kind)} · ${profile.address}${profile.speaker.isNotEmpty ? ' · ${profile.speaker}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => _activate(profile),
                              trailing: PopupMenuButton<String>(
                                tooltip: 'Engine options',
                                onSelected: (action) {
                                  if (action == 'edit') _editProfile(profile);
                                  if (action == 'delete') {
                                    _deleteProfile(profile);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Edit'),
                                  ),
                                  PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Remove'),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.md),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton.tonalIcon(
                          onPressed: () => _editProfile(),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('Add neural engine'),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader('Synthesis test'),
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
                              TextField(
                                controller: _sample,
                                minLines: 2,
                                maxLines: 4,
                                decoration: const InputDecoration(
                                  labelText: 'Sample passage',
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: _testing ? null : _testActiveEngine,
                                icon: _testing
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.play_arrow_rounded),
                                label: Text(
                                  _testing ? 'Synthesizing…' : 'Test synthesis',
                                ),
                              ),
                              if (_testStatus != null) ...[
                                const SizedBox(height: Space.sm),
                                Text(
                                  _testStatus!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: _testError
                                        ? colors.error
                                        : colors.primary,
                                  ),
                                ),
                              ],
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

class _ProfileEditorSheet extends StatefulWidget {
  const _ProfileEditorSheet({this.existing});
  final AudioEngineProfile? existing;

  @override
  State<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends State<_ProfileEditorSheet> {
  late ServerKind _kind = widget.existing?.kind ?? ServerKind.openai;
  late final _name = TextEditingController(
    text: widget.existing?.name ?? 'Kokoro Local',
  );
  late final _address = TextEditingController(
    text: widget.existing?.address ?? 'http://127.0.0.1:8880',
  );
  late final _model = TextEditingController(
    text: widget.existing?.model.isNotEmpty == true
        ? widget.existing!.model
        : 'kokoro',
  );
  late final _speaker = TextEditingController(
    text: widget.existing?.speaker ?? 'af_heart',
  );
  late final _language = TextEditingController(
    text: widget.existing?.language ?? '',
  );
  late final _speed = TextEditingController(
    text: '${widget.existing?.speed ?? 1.0}',
  );
  late final _apiName = TextEditingController(
    text: widget.existing?.apiName ?? 'predict',
  );
  late final _parameters = TextEditingController(
    text: widget.existing?.parameters ?? '["{text}"]',
  );
  late final _outputIndex = TextEditingController(
    text: '${widget.existing?.outputIndex ?? 0}',
  );
  late bool _legacy = widget.existing?.legacy ?? false;
  String? _error;

  @override
  void dispose() {
    for (final c in [
      _name,
      _address,
      _model,
      _speaker,
      _language,
      _speed,
      _apiName,
      _parameters,
      _outputIndex,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _applyTemplate(ServerKind kind) {
    setState(() {
      _kind = kind;
      _error = null;
      if (widget.existing == null) {
        switch (kind) {
          case ServerKind.openai:
            _name.text = 'Kokoro Local';
            _address.text = 'http://127.0.0.1:8880';
            _model.text = 'kokoro';
            _speaker.text = 'af_heart';
          case ServerKind.piper:
            _name.text = 'Piper Local';
            _address.text = 'http://127.0.0.1:5000';
            _speaker.text = '';
          case ServerKind.coqui:
            _name.text = 'Coqui Local';
            _address.text = 'http://127.0.0.1:5002';
            _speaker.text = '';
          case ServerKind.gradio:
            _name.text = 'Gradio TTS';
            _address.text = 'http://127.0.0.1:7860';
            _apiName.text = 'predict';
            _parameters.text = '["{text}"]';
        }
      }
    });
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a display name for this engine.');
      return;
    }
    try {
      final profile = AudioEngineProfile(
        id:
            widget.existing?.id ??
            'tts_${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        kind: _kind,
        address: _address.text.trim(),
        model: _model.text.trim(),
        speaker: _speaker.text.trim(),
        language: _language.text.trim(),
        speed: double.tryParse(_speed.text.trim()) ?? -1,
        apiName: _apiName.text.trim(),
        parameters: _parameters.text.trim(),
        outputIndex: int.tryParse(_outputIndex.text.trim()) ?? -1,
        legacy: _legacy,
      );
      // Validate endpoint and fields via domain factory before saving.
      profile.toServer();
      Navigator.of(context).pop(profile);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.existing == null
                      ? 'Add neural TTS engine'
                      : 'Edit neural TTS engine',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const CloseButton(),
            ],
          ),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final kind in ServerKind.values)
                ChoiceChip(
                  label: Text(engineName(kind)),
                  selected: _kind == kind,
                  onSelected: (_) => _applyTemplate(kind),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Profile name'),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              labelText: 'Server base URL',
              helperText: 'HTTPS or local HTTP (127.0.0.1). Must return WAV.',
            ),
          ),
          if (_kind == ServerKind.openai) ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _model,
              decoration: const InputDecoration(labelText: 'Model'),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _speaker,
              decoration: const InputDecoration(labelText: 'Voice'),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _speed,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Speed (0.25–4.0)'),
            ),
          ] else if (_kind == ServerKind.piper) ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _speaker,
              decoration: const InputDecoration(
                labelText: 'Piper voice (optional)',
              ),
            ),
          ] else if (_kind == ServerKind.coqui) ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _speaker,
              decoration: const InputDecoration(
                labelText: 'Speaker ID (optional)',
              ),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _language,
              decoration: const InputDecoration(
                labelText: 'Language code (optional)',
              ),
            ),
          ] else ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _apiName,
              decoration: const InputDecoration(labelText: 'API name'),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _parameters,
              decoration: const InputDecoration(
                labelText: 'JSON inputs (use "{text}" once)',
              ),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _outputIndex,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Audio output index',
              ),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Legacy Gradio endpoint'),
              value: _legacy,
              onChanged: (v) => setState(() => _legacy = v),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: Space.sm),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: Space.md),
          FilledButton(onPressed: _save, child: const Text('Save engine')),
        ],
      ),
    );
  }
}
