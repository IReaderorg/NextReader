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
      _pending = false;
      _downloading = false;
      _state = result;
    });
  }

  Future<void> _check({bool download = false}) async {
    if (_pending || _confirming || ModalRoute.isCurrentOf(context) != true) return;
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
              onPressed: _pending ? null : () => _check(),
              child: Text(check),
            ),
            if (!_pending && _state == DeviceModelState.missing)
              FilledButton.tonalIcon(
                icon: const Icon(Icons.download_outlined),
                onPressed: _pending ? null : () => _check(download: true),
                label: Text(download),
              ),
          ],
        ),
      ],
    );
  }
}
