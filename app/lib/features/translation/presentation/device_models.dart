part of 'editors.dart';

class _DeviceModels extends StatefulWidget {
  const _DeviceModels({
    super.key,
    required this.nano,
    required this.source,
    required this.target,
  });
  final bool nano;
  final TextEditingController source;
  final TextEditingController target;

  @override
  State<_DeviceModels> createState() => _DeviceModelsState();
}

class _DeviceModelsState extends State<_DeviceModels>
    with WidgetsBindingObserver {
  // Keep only in-flight downloads so reopening an editor can observe the
  // same approval. A completed request never authorizes another download.
  static final _downloads = <(bool, String, String), Future<DeviceModelState>>{};
  bool _pending = false;
  bool _downloading = false;
  bool _confirming = false;
  Future<List<String>?>? _installed;
  bool _removing = false;
  int _revision = 0;
  late (String, String) _languages;
  DeviceModelState? _state;
  (String, String) get _pair => (
    widget.source.text.trim().toLowerCase(),
    widget.target.text.trim().toLowerCase(),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.source.addListener(_changed);
    widget.target.addListener(_changed);
    _reset();
  }

  @override
  void didUpdateWidget(_DeviceModels oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source == oldWidget.source &&
        widget.target == oldWidget.target &&
        widget.nano == oldWidget.nano) return;
    oldWidget.source.removeListener(_changed);
    oldWidget.target.removeListener(_changed);
    widget.source.addListener(_changed);
    widget.target.addListener(_changed);
    _reset();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_pending) {
      setState(_reset);
    } else if (state == AppLifecycleState.paused && _removing) {
      setState(_reset);
    } else if (state == AppLifecycleState.paused && _confirming) {
      _revision++;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.source.removeListener(_changed);
    widget.target.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_pair != _languages) setState(_reset);
  }

  (bool, String, String) get _key =>
      widget.nano ? (true, '', '') : (false, _languages.$1, _languages.$2);

  void _reset() {
    _languages = _pair;
    _state = null;
    _installed = null;
    _removing = false;
    final request = ++_revision;
    final active = _downloads[_key];
    _pending = _downloading = active != null;
    if (active != null) _observe(active, request);
  }

  Future<void> _observe(Future<DeviceModelState> task, int request) async {
    DeviceModelState result;
    try {
      result = await task;
    } catch (_) {
      result = DeviceModelState.unavailable;
    }
    if (!mounted || request != _revision) return;
    setState(() {
      if (_downloading && _installed != null) {
        _installed = DeviceTranslation.installedLanguages();
      }
      _pending = false;
      _downloading = false;
      _state = result;
    });
  }

  Future<void> _check({bool download = false}) async {
    if (_pending || _confirming || _removing ||
        ModalRoute.isCurrentOf(context) != true) return;
    if (download && _state != DeviceModelState.missing) return;
    if (_downloads.containsKey(_key)) {
      setState(_reset);
      return;
    }
    final pair = _pair;
    final request = ++_revision;
    final s = context.l10n;
    final action = widget.nano ? s.deviceNanoDownload : s.deviceDownload;
    if (download) {
      _confirming = true;
      try {
        final approved = await confirmReaderAction(
          context,
          action,
          widget.nano ? s.deviceNanoConsent : s.deviceConsent(pair.$1, pair.$2),
          action: action,
        );
        if (!approved || !mounted || request != _revision ||
            ModalRoute.isCurrentOf(context) != true) return;
      } finally {
        _confirming = false;
      }
    }
    final key = _key;
    final active = _downloads[key];
    setState(() {
      _pending = true;
      _downloading = download || active != null;
    });
    final task = active ?? DeviceTranslation.models(
      pair.$1,
      pair.$2,
      approvedDownload: download,
      nano: widget.nano,
    );
    if (download && active == null) _downloads[key] = task;
    try {
      await _observe(task, request);
    } finally {
      if (download && active == null) _downloads.remove(key);
    }
  }

  String _packName(AppStrings s, String code) {
    if (code == 'zh') return s.communityPair(s.readerTranslationChinese, code);
    return AppStrings.localeFor(code) == null
        ? code
        : s.communityPair(s.languageName(code), code);
  }

  String? _role(AppStrings s, String code) {
    if (code == _languages.$1) return s.readerTranslationOrigin;
    if (code == _languages.$2) return s.readerTranslationTarget;
    return null;
  }

  Future<void> _remove(String code) async {
    if (widget.nano || !DeviceTranslation.supported || code.toLowerCase() == 'en' ||
        _removing || _pending || _confirming || _installed == null ||
        ModalRoute.isCurrentOf(context) != true) return;
    final request = ++_revision;
    final s = context.l10n;
    final name = _packName(s, code);
    bool current() =>
        mounted && request == _revision &&
        ModalRoute.isCurrentOf(context) == true;
    setState(() => _removing = true);
    var refresh = false;
    try {
      final approved = await confirmReaderAction(
        context,
        s.mlKitRemove(name),
        [
          if (_role(s, code) case final role?) role,
          s.mlKitRemoveEffect,
        ].join('\n\n'),
        action: s.remove,
      );
      if (!approved || !current()) return;
      refresh = true;
      // Another editor or Android may have changed the inventory during review.
      final latest = await DeviceTranslation.installedLanguages();
      if (!mounted || !current()) return;
      if (latest == null || !latest.contains(code)) {
        notify(context, latest == null ? s.mlKitListFailed : s.mlKitPackGone);
        return;
      }
      final result = await DeviceTranslation.removeLanguage(code, approved: true);
      if (!mounted || !current()) return;
      final labels = context.l10n;
      notify(context, switch (result) {
        DeviceModelState.missing => labels.mlKitRemoved(_packName(labels, code)),
        DeviceModelState.busy || DeviceModelState.downloading => labels.mlKitBusy,
        _ => labels.mlKitRemoveFailed,
      });
    } catch (_) {
      if (mounted && current()) notify(context, context.l10n.mlKitRemoveFailed);
    } finally {
      if (mounted && request == _revision) {
        setState(() {
          _removing = false;
          if (refresh) {
            _state = null;
            _installed = DeviceTranslation.installedLanguages();
          }
        });
        if (refresh && current()) await _check();
      }
    }
  }

  Widget _packs(BuildContext context, Future<List<String>?> inventory) {
    final s = context.l10n;
    final enabled = !_pending && !_removing;
    return FutureBuilder<List<String>?>(
      future: inventory,
      builder: (context, result) {
        if (result.connectionState != ConnectionState.done) {
          return LinearProgressIndicator(semanticsLabel: s.mlKitInstalled);
        }
        final codes = result.data
            ?.where((code) => code.isNotEmpty && code.toLowerCase() != 'en')
            .toList(growable: false);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.mlKitShared, style: Theme.of(context).textTheme.bodySmall),
            if (_removing) LinearProgressIndicator(semanticsLabel: s.remove),
            if (codes == null || codes.isEmpty)
              Semantics(
                liveRegion: true,
                child: Text(codes == null ? s.mlKitListFailed : s.mlKitEmpty),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .45,
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  primary: false,
                  itemCount: codes.length,
                  itemBuilder: (context, index) {
                    final code = codes[index];
                    final role = _role(s, code);
                    final name = _packName(s, code);
                    return ListTile(
                      key: ValueKey(code),
                      contentPadding: EdgeInsets.zero,
                      title: Text(name),
                      selected: role != null,
                      subtitle: role == null ? null : Text(role),
                      trailing: IconButton(
                        tooltip: s.mlKitRemove(name),
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: enabled ? () => _remove(code) : null,
                      ),
                    );
                  },
                ),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: enabled
                    ? () => setState(() {
                        _installed = DeviceTranslation.installedLanguages();
                      })
                    : null,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(codes == null ? s.retry : s.refresh),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final check = widget.nano ? s.deviceNanoCheck : s.deviceCheck;
    final download = widget.nano ? s.deviceNanoDownload : s.deviceDownload;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_pending) ...[
          Text(_downloading ? download : check),
          const SizedBox(height: Space.sm),
          LinearProgressIndicator(semanticsLabel: _downloading ? download : check),
          const SizedBox(height: Space.sm),
        ] else if (_state case final status?)
          Semantics(
            liveRegion: true,
            child: Text(status.messageForModel(s, nano: widget.nano)),
          ),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            OutlinedButton(
              onPressed: _pending || _removing ? null : () => _check(),
              child: Text(check),
            ),
            if (!_pending && _state == DeviceModelState.missing)
              FilledButton.tonalIcon(
                icon: const Icon(Icons.download_outlined),
                onPressed: _removing ? null : () => _check(download: true),
                label: Text(download),
              ),
          ],
        ),
        if (!widget.nano && DeviceTranslation.supported) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.mlKitInstalled),
            trailing: Icon(_installed == null ? Icons.expand_more : Icons.expand_less),
            onTap: _pending || _removing
                ? null
                : () => setState(() {
                    _installed = _installed == null
                        ? DeviceTranslation.installedLanguages()
                        : null;
                  }),
          ),
          if (_installed case final inventory?) _packs(context, inventory),
        ],
      ],
    );
  }
}
