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
}) async {
  if (!context.mounted ||
      ModalRoute.isCurrentOf(context) == false ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
      SecurityScope.maybeOf(context)?.sealed == true ||
      active?.call() == false) {
    return;
  }
  await Navigator.of(context).push<void>(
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
}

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
  final _currentRow = GlobalKey();
  DeviceVoice? _currentVoice;
  int _currentIndex = -1;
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
  int? _installerRevision;
  int _interaction = 0;
  VoidCallback? _cancelAudition;
  late final AppLifecycleListener _lifecycle;
  late String _engine = widget.engine;
  String? _initialEngine;
  SecurityController? _owner;
  int? _session;
  int? _filterRevision;
  bool _initialized = false;
  bool _sealed = false;

  bool get _blocked =>
      !_validSession ||
      _choosing ||
      _confirming ||
      _installing ||
      _cancelAudition != null;

  void _setAudition(VoidCallback? cancel) {
    if (mounted) setState(() => _cancelAudition = cancel);
  }

  bool get _validSession =>
      !_sealed &&
      _owner?.sealed != true &&
      _owner?.coverSession == _session &&
      widget.filters?._revision == _filterRevision;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        ++_interaction;
        _cancelAudition?.call();
      },
      onResume: () {
        if (!mounted) return;
        final refresh = _installerRevision == _revision;
        _installerRevision = null;
        if (refresh) _refresh();
        // Rebind actions even if a background visit left the catalog intact.
        setState(() {});
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final sealed = owner?.sealed == true;
    if (_initialized &&
        identical(owner, _owner) &&
        owner?.coverSession == _session &&
        sealed == _sealed) {
      return;
    }
    _cancelAudition?.call();
    _initialized = true;
    _owner = owner;
    _session = owner?.coverSession;
    _sealed = sealed;
    _revision++;
    _filter?.cancel();
    _catalog = null;
    _currentVoice = null;
    _currentIndex = -1;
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
    _voices =
        _catalog
            ?.filtered(
              tag: _language,
              query: _search.text,
              offlineOnly: _offline,
            )
            .toList(growable: false) ??
        const [];
    final current = _currentVoice;
    _currentIndex = current == null ? -1 : _voices.indexOf(current);
  }

  Future<void> _returnToCurrent() async {
    final engine = _initialEngine;
    final interaction = _interaction;
    if (engine == null ||
        _loading ||
        _choosing ||
        _confirming ||
        _installing ||
        _cancelAudition != null ||
        !_active()) {
      return;
    }
    FocusScope.of(context).unfocus();
    if (engine != _engine) {
      final request = _revision + 1;
      await _load(engine);
      if (!mounted ||
          interaction != _interaction ||
          request != _revision ||
          _failed ||
          _engine != engine ||
          !_active()) {
        return;
      }
    }
    if (_currentVoice == null) return;
    // Keep filters that already include the selection. Only broaden the
    // result set on an explicit return to a filtered-out voice.
    if (_filter?.isActive == true) setState(_filterVoices);
    if (_currentIndex < 0) _clearFilters();
    final revision = _revision;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        !_validSession ||
        interaction != _interaction ||
        _revision != revision ||
        widget.active?.call() == false ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final row = _currentRow.currentContext;
    if (row != null && row.mounted) await Scrollable.ensureVisible(row);
  }

  void _query(String value) {
    final filtering = _filter?.isActive == true;
    _filter?.cancel();
    if (value.isEmpty || (_catalog?.voices.length ?? 0) <= 80) {
      setState(_filterVoices);
      return;
    }
    _filter = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(_filterVoices);
    });
    // Invalidate old results once per burst, not once per keystroke.
    if (!filtering) setState(() {});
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
        final result =
            cached != null &&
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
        _initialEngine ??= widget.engine.isEmpty
            ? result.engine
            : widget.engine;
        _engine = result.engine;
        _currentVoice = _engine == _initialEngine && widget.voice.isNotEmpty
            ? result.voices.where((v) => v.id == widget.voice).firstOrNull
            : null;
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
    if (!mounted ||
        !_validSession ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    if (SecurityScope.maybeOf(context)?.sealed == true) return false;
    if (widget.active?.call() != false) return true;
    notify(context, context.l10n.speechMoved);
    return false;
  }

  Future<void> _install() async {
    if (_cancelAudition != null ||
        _installing ||
        _confirming ||
        _catalog?.canInstall != true ||
        _catalog?.engine != _engine ||
        _loading ||
        _choosing ||
        _failed ||
        !_active()) {
      return;
    }
    final revision = _revision;
    widget.filters?._catalog = null;
    // Launch completion and returning from the system installer are
    // distinct events. Suppress overlapping calls, even before focus moves.
    _installerRevision = revision;
    setState(() => _installing = true);
    try {
      await widget.repository.installVoices(_engine);
    } on Exception {
      if (!mounted || revision != _revision) return;
      _installerRevision = null;
      if (_active()) notify(context, context.l10n.voiceInstallFailed);
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _choose(DeviceVoice voice) async {
    final catalog = _catalog;
    if (_cancelAudition != null ||
        _choosing ||
        _confirming ||
        _installing ||
        _loading ||
        _failed ||
        _filter?.isActive == true ||
        !voice.installed ||
        catalog == null ||
        catalog.engine != _engine ||
        !_voices.contains(voice) ||
        !_active()) {
      return;
    }
    final engine = catalog.engine;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final revision = _revision;
    final interaction = _interaction;
    bool current() =>
        mounted &&
        _validSession &&
        interaction == _interaction &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session &&
        revision == _revision;
    final bench = widget.filters != null;
    if (voice.online || bench) {
      final labels = context.l10n;
      final name = catalog.engines[engine] ?? engine;
      setState(() => _confirming = true);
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
            widget.active?.call() == false ||
            !agreed ||
            _loading ||
            _failed ||
            !identical(catalog, _catalog) ||
            _engine != engine) {
          return;
        }
      } finally {
        if (mounted) setState(() => _confirming = false);
      }
    } else if (!current() || widget.active?.call() == false) {
      return;
    }
    setState(() => _choosing = true);
    try {
      await widget.repository.chooseVoice(engine, voice);
      // The confirmed voice event may invalidate the bench guard before
      // the command returns. Only dismiss the exact picker that applied it.
      if (mounted && current() && (bench || widget.active?.call() != false)) {
        Navigator.of(context).pop();
      }
    } on Exception {
      if (mounted && current() && widget.active?.call() != false) {
        widget.filters?._catalog = null;
        notify(context, context.l10n.voiceChooseFailed);
      }
    } finally {
      if (mounted && route?.isActive == true) {
        setState(() => _choosing = false);
        if (_catalog == null && _validSession) unawaited(_load(_engine));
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
    final interaction = _interaction;
    final revision = _revision;
    final blocked = _blocked;
    final canPick = !blocked && _filter?.isActive != true;
    bool currentCatalog() =>
        mounted &&
        interaction == _interaction &&
        revision == _revision &&
        identical(catalog, _catalog) &&
        !_blocked &&
        _active();
    final filtered =
        _offline || _language != null || _search.text.trim().isNotEmpty;
    final otherEngine =
        _engine != _initialEngine &&
        catalog?.engines.containsKey(_initialEngine) == true;
    final pinned = _currentIndex;
    Widget voiceRow(DeviceVoice voice, {bool selected = false}) => ListTile(
      key: selected ? _currentRow : ObjectKey(voice),
      selected: selected,
      selectedTileColor: colors.secondaryContainer,
      enabled: voice.installed && canPick,
      leading: Icon(
        selected && audition != null
            ? Icons.check_circle_outline
            : voice.online
            ? Icons.cloud_outlined
            : Icons.record_voice_over_outlined,
      ),
      title: Text(voice.label),
      subtitle: Text(
        !voice.installed
            ? labels.voiceNotInstalled(voice.language)
            : voice.online
            ? labels.voiceOnline(voice.language)
            : labels.voiceOffline(voice.language),
      ),
      trailing: audition != null && voice.installed
          ? IconButton(
              tooltip: labels.listeningPreviewNamedVoice(voice.label),
              icon: const Icon(Icons.play_arrow_rounded),
              onPressed: !canPick
                  ? null
                  : () {
                      if (currentCatalog()) {
                        unawaited(_audition(audition, voice));
                      }
                    },
            )
          : selected
          ? const Icon(Icons.check)
          : null,
      onTap: !canPick || !voice.installed
          ? null
          : () {
              if (currentCatalog()) unawaited(_choose(voice));
            },
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(labels.voiceSelection),
        actions: [
          if (otherEngine ||
              !_failed &&
                  _currentVoice != null &&
                  (filtered || voices.length > 6))
            IconButton(
              tooltip: otherEngine
                  ? labels.currentEngine
                  : labels.offlineCurrentSelection,
              icon: const Icon(Icons.my_location_rounded),
              onPressed: _loading || blocked ? null : _returnToCurrent,
            ),
          IconButton(
            tooltip: labels.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loading || blocked ? null : _refresh,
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
                if (_loading || _choosing || _installing)
                  const SliverToBoxAdapter(child: LinearProgressIndicator()),
                if (catalog != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: Space.gutter,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.filters != null) ...[
                            Text(
                              audition == null
                                  ? labels.listeningFlowVoiceSelectionHint
                                  : labels.listeningAuditionHint,
                            ),
                            const SizedBox(height: Space.sm),
                          ],
                          if (catalog.engines.length > 1)
                            _Choice(
                              label: labels.ttsEngine,
                              value: catalog.engines.containsKey(_engine)
                                  ? _engine
                                  : null,
                              options: catalog.engines,
                              onChanged: blocked
                                  ? null
                                  : (value) {
                                      if (currentCatalog() &&
                                          catalog.engines.containsKey(value)) {
                                        unawaited(_load(value));
                                      }
                                    },
                            ),
                          const SizedBox(height: Space.sm),
                          TextField(
                            controller: _search,
                            readOnly: blocked,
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
                                      onPressed: blocked
                                          ? null
                                          : () {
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
                            onChanged: blocked
                                ? null
                                : (value) {
                                    if (!currentCatalog()) return;
                                    setState(() {
                                      _language = value.isEmpty ? null : value;
                                      _filterVoices();
                                    });
                                  },
                          ),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilterChip(
                                label: Text(labels.offline),
                                selected: _offline,
                                onSelected: blocked
                                    ? null
                                    : (value) {
                                        if (!currentCatalog()) return;
                                        setState(() {
                                          _offline = value;
                                          _filterVoices();
                                        });
                                      },
                              ),
                              if (filtered)
                                TextButton(
                                  onPressed: blocked ? null : _clearFilters,
                                  child: Text(labels.clearFilters),
                                ),
                              if (catalog.canInstall)
                                TextButton.icon(
                                  onPressed: _loading || blocked || _failed
                                      ? null
                                      : () {
                                          if (currentCatalog()) {
                                            unawaited(_install());
                                          }
                                        },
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
                        onPressed: blocked ? null : _refresh,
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
                else if (!_loading) ...[
                  // A single, measured row lets us reveal the real selection
                  // even when distant voices haven't been built yet.
                  if (pinned >= 0)
                    SliverToBoxAdapter(
                      child: voiceRow(voices[pinned], selected: true),
                    ),
                  SliverList.builder(
                    itemCount: voices.length - (pinned >= 0 ? 1 : 0),
                    itemBuilder: (_, index) => voiceRow(
                      voices[pinned >= 0 && index >= pinned
                          ? index + 1
                          : index],
                    ),
                  ),
                ],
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
