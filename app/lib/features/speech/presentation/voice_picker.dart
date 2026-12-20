import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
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
  bool _confirming = false;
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
      notify(context, context.l10n.voiceInstallFailed);
    }
  }

  Future<void> _choose(DeviceVoice voice) async {
    final catalog = _catalog;
    if (_choosing ||
        _confirming ||
        _loading ||
        _failed ||
        !voice.installed ||
        catalog == null) {
      return;
    }
    final engine = catalog.engine;
    final route = ModalRoute.of(context);
    if (voice.online) {
      final labels = context.l10n;
      final name = catalog.engines[engine] ?? engine;
      _confirming = true;
      try {
        final agreed = await confirmReaderAction(
          context,
          labels.voiceConsent,
          labels.voiceConsentDetail(
            name.trim().isEmpty ? labels.systemDefault : name,
          ),
          action: labels.continueAction,
        );
        // A device installer can refresh the catalog while this dialog is open.
        if (!mounted ||
            route?.isCurrent != true ||
            !agreed ||
            _loading ||
            _failed ||
            !identical(catalog, _catalog) ||
            _engine != engine) {
          return;
        }
      } finally {
        _confirming = false;
      }
    }
    setState(() => _choosing = true);
    try {
      await widget.repository.chooseVoice(engine, voice);
      if (mounted && route?.isCurrent == true) Navigator.of(context).pop();
    } on Exception {
      if (mounted && route?.isCurrent == true) {
        notify(context, context.l10n.voiceChooseFailed);
      }
    } finally {
      if (mounted && route?.isActive == true) setState(() => _choosing = false);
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
                          !v.installed
                              ? labels.voiceNotInstalled(v.language)
                              : v.online
                              ? labels.voiceOnline(v.language)
                              : labels.voiceOffline(v.language),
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
