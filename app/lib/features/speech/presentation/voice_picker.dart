import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/server_session.dart' show newSpeechToken;
import '../domain/voices.dart';

part 'voice_audition.dart';

/// Kept only for the lifetime of the bench comparing voices.
class VoicePickerFilters {
  String query = '';
  String? language;
  bool offline = false;
  VoiceRepository? _repository;
  SecurityController? _owner;
  int? _session;
  int _revision = 0;
  VoiceCatalog? _catalog;
  String? _requested;

  void clear() {
    _revision++;
    _catalog = null;
    _requested = null;
    _repository = null;
    _owner = null;
    _session = null;
    query = '';
    language = null;
    offline = false;
  }

  void _bind(VoiceRepository repository, SecurityController? owner) {
    if (_repository != null &&
        (!identical(_repository, repository) ||
            !identical(_owner, owner) ||
            _session != owner?.coverSession ||
            owner?.sealed == true)) {
      clear();
    }
    _repository = repository;
    _owner = owner;
    _session = owner?.coverSession;
  }
}

Future<void> showVoicePicker(
  BuildContext context, {
  required VoiceRepository repository,
  required String engine,
  required String voice,
  bool Function()? active,
  VoicePickerFilters? filters,
  TextEditingController? sample,
  Listenable? invalidated,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => _VoicePicker(
      repository: repository,
      engine: engine,
      voice: voice,
      active: active,
      filters: filters,
      sample: sample,
      invalidated: invalidated,
    ),
  ),
);

class _VoicePicker extends StatefulWidget {
  const _VoicePicker({
    required this.repository,
    required this.engine,
    required this.voice,
    required this.active,
    required this.filters,
    required this.sample,
    required this.invalidated,
  });
  final VoiceRepository repository;
  final String engine;
  final String voice;
  final bool Function()? active;
  final VoicePickerFilters? filters;
  final TextEditingController? sample;
  final Listenable? invalidated;

  @override
  State<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<_VoicePicker> {
  VoiceCatalog? _catalog;
  String? _language;
  final _search = TextEditingController();
  Timer? _filter;
  List<DeviceVoice> _voices = const [];
  Map<String, String> _languages = const {};
  int _revision = 0;
  bool _offline = false;
  bool _loading = false;
  bool _failed = false;
  bool _choosing = false;
  bool _confirming = false;
  bool _installing = false;
  VoidCallback? _cancelAudition;
  late final AppLifecycleListener _lifecycle;
  late String _engine = widget.engine;
  String? _initialEngine;
  SecurityController? _owner;
  int? _session;
  int? _filterRevision;
  bool _initialized = false;
  bool _sealed = false;

  bool get _validSession =>
      !_sealed &&
      _owner?.sealed != true &&
      _owner?.coverSession == _session &&
      widget.filters?._revision == _filterRevision;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () => _cancelAudition?.call(),
      onResume: () {
        if (_installing) {
          _installing = false;
          _refresh();
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final sealed = owner?.sealed == true;
    if (_initialized && identical(owner, _owner) &&
        owner?.coverSession == _session && sealed == _sealed) return;
    _cancelAudition?.call();
    _initialized = true;
    _owner = owner;
    _session = owner?.coverSession;
    _sealed = sealed;
    _revision++;
    _filter?.cancel();
    _catalog = null;
    _voices = const [];
    _languages = const {};
    final filters = widget.filters;
    filters?._bind(widget.repository, owner);
    _filterRevision = filters?._revision;
    if (!_installing || _sealed) {
      _search.text = filters?.query ?? '';
      _language = filters?.language;
      _offline = filters?.offline ?? false;
    }
    if (_sealed) return;
    _load(_engine);
  }

  @override
  void dispose() {
    _cancelAudition?.call();
    final filters = widget.filters;
    if (filters != null && _validSession) {
      filters.query = _search.text;
      filters.language = _language;
      filters.offline = _offline;
    }
    _revision++;
    _filter?.cancel();
    _lifecycle.dispose();
    _search.dispose();
    super.dispose();
  }

  void _clearFilters() {
    setState(() {
      _search.clear();
      _language = null;
      _offline = false;
      _filterVoices();
    });
  }

  void _filterVoices() {
    _filter?.cancel();
    _voices = _catalog?.filtered(
          tag: _language,
          query: _search.text,
          offlineOnly: _offline,
        ).toList(growable: false) ??
        const [];
  }

  void _query(String value) {
    _filter?.cancel();
    if (value.isEmpty || (_catalog?.voices.length ?? 0) <= 80) {
      setState(_filterVoices);
      return;
    }
    _filter = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(_filterVoices);
    });
  }

  void _refresh() {
    if (!_validSession || _choosing) return;
    widget.filters?._catalog = null;
    _load(_engine);
  }

  Future<void> _load(String engine) async {
    if (!mounted || _choosing || !_validSession) return;
    _cancelAudition?.call();
    final running = _loading;
    _revision++;
    setState(() {
      _loading = true;
      _failed = false;
      _engine = engine;
    });
    if (running) return;
    // Platform discovery may still be switching engines. Serialize calls
    // and retain only the last choice or installer refresh.
    while (mounted && _validSession) {
      final revision = _revision;
      try {
        final filters = widget.filters;
        final requested = _engine;
        final cached = filters?._catalog;
        final result = cached != null &&
                (cached.engine == requested || filters?._requested == requested)
            ? cached
            : await widget.repository.voiceCatalog(requested);
        if (!mounted) return;
        if (revision != _revision) continue;
        if (!_validSession) break;
        if (filters != null && !_installing && result.voices.isNotEmpty) {
          filters._catalog = result;
          filters._requested = requested;
        }
        _catalog = result;
        _initialEngine ??= widget.engine.isEmpty ? result.engine : widget.engine;
        _engine = result.engine;
        _languages = {
          for (final v in result.voices)
            if (v.tag.isNotEmpty)
              v.tag: v.language.isEmpty || v.language == v.tag
                  ? v.tag
                  : '${v.language} (${v.tag})',
        };
        if (!_languages.containsKey(_language)) _language = null;
        _filterVoices();
      } on Exception {
        if (!mounted) return;
        if (revision != _revision) continue;
        _failed = true;
      }
      setState(() => _loading = false);
      return;
    }
    if (mounted) setState(() => _loading = false);
  }

  bool _active() {
    if (!mounted || !_validSession || ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    if (SecurityScope.maybeOf(context)?.sealed == true) return false;
    if (widget.active?.call() != false) return true;
    notify(context, context.l10n.speechMoved);
    return false;
  }

  Future<void> _install() async {
    if (_cancelAudition != null || _loading || _choosing || _failed || !_active()) return;
    final revision = _revision;
    widget.filters?._catalog = null;
    _installing = true;
    try {
      await widget.repository.installVoices(_engine);
    } on Exception {
      _installing = false;
      if (!mounted || revision != _revision || !_active()) return;
      notify(context, context.l10n.voiceInstallFailed);
    }
  }

  Future<void> _choose(DeviceVoice voice) async {
    final catalog = _catalog;
    if (_cancelAudition != null ||
        _choosing ||
        _confirming ||
        _loading ||
        _failed ||
        _filter?.isActive == true ||
        !voice.installed ||
        catalog == null ||
        !_voices.contains(voice) ||
        !_active()) {
      return;
    }
    final engine = catalog.engine;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final revision = _revision;
    bool current() =>
        mounted &&
        _validSession &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session &&
        revision == _revision &&
        widget.active?.call() != false;
    final bench = widget.filters != null;
    if (voice.online || bench) {
      final labels = context.l10n;
      final name = catalog.engines[engine] ?? engine;
      _confirming = true;
      try {
        final agreed = await confirmReaderAction(
          context,
          voice.online ? labels.voiceConsent : labels.selectVoice,
          [
            if (bench) labels.listeningFlowApplyVoice(voice.label),
            if (voice.online)
              labels.voiceConsentDetail(
                name.trim().isEmpty ? labels.systemDefault : name,
              ),
          ].join('\n\n'),
          action: bench ? labels.selectVoice : labels.continueAction,
        );
        // A device installer can refresh the catalog while this dialog is open.
        if (!current() ||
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
      if (mounted && current()) Navigator.of(context).pop();
    } on Exception {
      if (mounted && current()) {
        widget.filters?._catalog = null;
        notify(context, context.l10n.voiceChooseFailed);
      }
    } finally {
      if (mounted && route?.isActive == true) {
        setState(() => _choosing = false);
        if (_catalog == null && _validSession) _load(_engine);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final catalog = _catalog;
    final colors = Theme.of(context).colorScheme;
    final voices = _voices;
    final audition = _auditionPort;
    final filtered =
        _offline || _language != null || _search.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(labels.voiceSelection),
        actions: [
          IconButton(
            tooltip: labels.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loading || _choosing ? null : _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                          if (widget.filters != null) ...[
                            Text(audition == null
                                ? labels.listeningFlowVoiceSelectionHint
                                : labels.listeningAuditionHint),
                            const SizedBox(height: Space.sm),
                          ],
                          if (catalog.engines.length > 1)
                            _Choice(
                              label: labels.ttsEngine,
                              value: catalog.engines.containsKey(_engine)
                                  ? _engine
                                  : null,
                              options: catalog.engines,
                              onChanged: _choosing ? null : _load,
                            ),
                          const SizedBox(height: Space.sm),
                          TextField(
                            controller: _search,
                            textInputAction: TextInputAction.search,
                            onChanged: _query,
                            onSubmitted: (_) => setState(_filterVoices),
                            decoration: InputDecoration(
                              labelText: labels.searchVoices,
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: labels.clear,
                                      icon: const Icon(Icons.close),
                                      onPressed: () {
                                        _search.clear();
                                        _query('');
                                      },
                                    ),
                            ),
                          ),
                          const SizedBox(height: Space.sm),
                          _Choice(
                            label: labels.language,
                            value: _language ?? '',
                            options: {'': labels.all, ..._languages},
                            onChanged: (v) => setState(() {
                              _language = v.isEmpty ? null : v;
                              _filterVoices();
                            }),
                          ),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilterChip(
                                label: Text(labels.offline),
                                selected: _offline,
                                onSelected: (value) => setState(() {
                                  _offline = value;
                                  _filterVoices();
                                }),
                              ),
                              if (filtered)
                                TextButton(
                                  onPressed: _choosing ? null : _clearFilters,
                                  child: Text(labels.clearFilters),
                                ),
                              if (catalog.canInstall)
                                TextButton.icon(
                                  onPressed: _loading || _choosing || _failed
                                      ? null
                                      : _install,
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
                        onPressed: _refresh,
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
                        filtered && catalog?.voices.isNotEmpty == true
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
                          _initialEngine == _engine &&
                          widget.voice == v.id;
                      return ListTile(
                        selected: selected,
                        selectedTileColor: colors.secondaryContainer,
                        enabled: v.installed && !_choosing,
                        leading: Icon(
                          selected && audition != null
                              ? Icons.check_circle_outline
                              : v.online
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
                        trailing: audition != null && v.installed
                            ? IconButton(
                                tooltip: labels.listeningPreviewNamedVoice(v.label),
                                icon: const Icon(Icons.play_arrow_rounded),
                                onPressed: _choosing ? null : () => _audition(audition, v),
                              )
                            : selected ? const Icon(Icons.check) : null,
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
  final ValueChanged<String>? onChanged;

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
    onChanged: onChanged == null
        ? null
        : (v) {
            if (v != null) onChanged?.call(v);
          },
  );
}
