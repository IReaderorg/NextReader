import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/voices.dart';

Future<void> showVoicePicker(
  BuildContext context, {
  required VoiceRepository repository,
  required String engine,
  required String voice,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        _VoicePicker(repository: repository, engine: engine, voice: voice),
  ),
);

class _VoicePicker extends StatefulWidget {
  const _VoicePicker({
    required this.repository,
    required this.engine,
    required this.voice,
  });
  final VoiceRepository repository;
  final String engine;
  final String voice;

  @override
  State<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<_VoicePicker> {
  VoiceCatalog? _catalog;
  String? _language;
  final _search = TextEditingController();
  bool _offline = false;
  bool _loading = false;
  bool _failed = false;
  bool _choosing = false;
  bool _installing = false;
  late final AppLifecycleListener _lifecycle;
  late String _engine = widget.engine;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_installing) {
          _installing = false;
          _load(_engine);
        }
      },
    );
    _load(_engine);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load(String engine) async {
    if (_loading || _choosing) return;
    setState(() {
      _loading = true;
      _failed = false;
      _engine = engine;
    });
    try {
      final result = await widget.repository.voiceCatalog(engine);
      if (!mounted) return;
      _catalog = result;
      _engine = result.engine;
      if (!result.voices.any((v) => v.tag == _language)) _language = null;
    } on Exception {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _install() async {
    if (_loading || _choosing) return;
    _installing = true;
    try {
      await widget.repository.installVoices(_engine);
    } on Exception {
      _installing = false;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Open your device speech settings to install voices.'),
        ),
      );
    }
  }

  Future<void> _choose(DeviceVoice voice) async {
    if (_choosing || _loading || !voice.installed) return;
    if (voice.online) {
      final labels = context.l10n;
      final agreed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Use an online voice?'),
          content: Text(
            '${_catalog!.engines[_engine] ?? _engine} may send chapter text to its speech service, including later chapters. This choice applies until you switch voices.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(labels.continueAction),
            ),
          ],
        ),
      );
      if (!mounted || agreed != true) return;
    }
    setState(() => _choosing = true);
    try {
      await widget.repository.chooseVoice(_engine, voice);
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (!mounted) return;
      setState(() => _choosing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not select this voice. Refresh and try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final catalog = _catalog;
    final colors = Theme.of(context).colorScheme;
    final voices =
        catalog
            ?.filtered(
              tag: _language,
              query: _search.text,
              offlineOnly: _offline,
            )
            .toList() ??
        const <DeviceVoice>[];
    final languages = {
      for (final v in catalog?.voices ?? const <DeviceVoice>[])
        v.tag: v.language,
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(labels.voiceSelection),
        actions: [
          IconButton(
            tooltip: labels.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loading || _choosing ? null : () => _load(_engine),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: CustomScrollView(
              slivers: [
                if (_loading || _choosing)
                  const SliverToBoxAdapter(child: LinearProgressIndicator()),
                if (catalog != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: Space.gutter,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (catalog.engines.length > 1)
                            _Choice(
                              label: labels.ttsEngine,
                              value: catalog.engines.containsKey(_engine)
                                  ? _engine
                                  : null,
                              options: catalog.engines,
                              onChanged: _load,
                            ),
                          const SizedBox(height: Space.sm),
                          TextField(
                            controller: _search,
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: labels.searchVoices,
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: labels.clear,
                                      icon: const Icon(Icons.close),
                                      onPressed: () => setState(_search.clear),
                                    ),
                            ),
                          ),
                          const SizedBox(height: Space.sm),
                          _Choice(
                            label: labels.language,
                            value: _language ?? '',
                            options: {'': labels.all, ...languages},
                            onChanged: (v) => setState(
                              () => _language = v.isEmpty ? null : v,
                            ),
                          ),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilterChip(
                                label: Text(labels.offline),
                                selected: _offline,
                                onSelected: (value) =>
                                    setState(() => _offline = value),
                              ),
                              if (catalog.canInstall)
                                TextButton.icon(
                                  onPressed: _install,
                                  icon: const Icon(Icons.download_outlined),
                                  label: Text(labels.download),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_failed)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: TextButton.icon(
                        onPressed: () => _load(_engine),
                        label: Text(labels.retry),
                        icon: const Icon(Icons.refresh),
                      ),
                    ),
                  )
                else if (!_loading && voices.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        _search.text.isNotEmpty
                            ? labels.noResultsFound
                            : labels.noVoicesAvailable,
                      ),
                    ),
                  )
                else if (!_loading)
                  SliverList.builder(
                    itemCount: voices.length,
                    itemBuilder: (_, index) {
                      final v = voices[index];
                      final selected =
                          (widget.engine.isEmpty || widget.engine == _engine) &&
                          widget.voice == v.id;
                      return ListTile(
                        selected: selected,
                        selectedTileColor: colors.secondaryContainer,
                        enabled: v.installed && !_choosing,
                        leading: Icon(
                          v.online
                              ? Icons.cloud_outlined
                              : Icons.record_voice_over_outlined,
                        ),
                        title: Text(v.label),
                        subtitle: Text(
                          '${v.language} · ${!v.installed
                              ? 'Not installed'
                              : v.online
                              ? labels.online
                              : labels.offline}',
                        ),
                        trailing: selected ? const Icon(Icons.check) : null,
                        onTap: () => _choose(v),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String label;
  final String? value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    key: ValueKey((label, value)),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final item in options.entries)
        DropdownMenuItem(
          value: item.key,
          child: Text(item.value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: (v) {
      if (v != null) onChanged(v);
    },
  );
}
