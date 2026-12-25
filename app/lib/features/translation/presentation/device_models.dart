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

class _DeviceModelsState extends State<_DeviceModels> {
  bool _pending = false;
  DeviceModelState? _state;
  (String, String) get _pair => (
    widget.source.text.trim().toLowerCase(),
    widget.target.text.trim().toLowerCase(),
  );

  @override
  void initState() {
    super.initState();
    widget.source.addListener(_changed);
    widget.target.addListener(_changed);
  }

  @override
  void dispose() {
    widget.source.removeListener(_changed);
    widget.target.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_state != null) setState(() => _state = null);
  }

  Future<void> _check({bool download = false}) async {
    if (_pending) return;
    final pair = _pair;
    final s = context.l10n;
    final action = widget.nano ? s.deviceNanoDownload : s.deviceDownload;
    if (download &&
        (!await confirmReaderAction(
              context,
              action,
              widget.nano
                  ? s.deviceNanoConsent
                  : s.deviceConsent(pair.$1, pair.$2),
              action: action,
            ) ||
            !mounted ||
            _pair != pair ||
            ModalRoute.of(context)?.isCurrent != true)) {
      return;
    }
    setState(() => _pending = true);
    final result = await DeviceTranslation.models(
      pair.$1,
      pair.$2,
      approvedDownload: download,
      nano: widget.nano,
    );
    if (!mounted) return;
    setState(() {
      _pending = false;
      _state = _pair == pair ? result : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_pending) const LinearProgressIndicator(),
        if (_state case final status?)
          Semantics(
            liveRegion: true,
            child: Text(status.messageForModel(s, nano: widget.nano)),
          ),
        Wrap(
          spacing: Space.sm,
          children: [
            OutlinedButton(
              onPressed: _pending ? null : () => _check(),
              child: Text(widget.nano ? s.deviceNanoCheck : s.deviceCheck),
            ),
            if (_state == DeviceModelState.missing)
              FilledButton.tonalIcon(
                icon: const Icon(Icons.download_outlined),
                onPressed: _pending ? null : () => _check(download: true),
                label: Text(
                  widget.nano ? s.deviceNanoDownload : s.deviceDownload,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
