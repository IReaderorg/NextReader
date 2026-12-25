part of 'sync_backup_page.dart';

class _PeerControls extends StatefulWidget {
  const _PeerControls({
    super.key,
    required this.store,
    required this.port,
    this.onChanged,
  });
  final PeerStore store;
  final int port;
  final VoidCallback? onChanged;

  @override
  State<_PeerControls> createState() => _PeerControlsState();
}

class _PeerControlsState extends State<_PeerControls>
    with WidgetsBindingObserver {
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _selected = <String>{};
  List<String> _saved = const [];
  List<String> _nearby = const [];
  LocalOffer? _offer;
  LocalPreview? _preview;
  Timer? _timer;
  bool _sending = false;
  bool _hidden = false;
  bool _busy = false;
  bool _ended = false;
  bool _discovering = false;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSaved();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final private = ReadingScope.maybeOf(context)?.incognito ?? false;
    final hidden =
        private ||
        security?.sealed == true ||
        security?.session.adultLocked == true;
    if (hidden && !_hidden) _end();
    _hidden = hidden;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) setState(_end);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _end();
    _code.dispose();
    _address.dispose();
    super.dispose();
  }

  bool _valid(int epoch) => mounted && epoch == _epoch && !_hidden;

  Future<void> _release(PeerStore store, String? offer, String? preview) async {
    try {
      if (offer != null) await store.active(offer, stop: true);
      if (preview != null) await store.finish(preview, const []);
    } catch (_) {
      // Both handles expire in the engine, including on an interrupted close.
    }
  }

  void _end() {
    _epoch++;
    _timer?.cancel();
    _timer = null;
    unawaited(_release(widget.store, _offer?.id, _preview?.id));
    _busy = false;
    _offer = null;
    _preview = null;
    _selected.clear();
    _code.clear();
    _ended = false;
  }

  void _error(Object error) {
    final s = context.l10n;
    notify(context, switch (error) {
      PeerIssue.invalid => s.peerInvalid,
      PeerIssue.denied => s.peerDenied,
      PeerIssue.network => s.peerNetwork,
      PeerIssue.busy => s.peerBusy,
      PeerIssue.limit => s.peerLimit,
      PeerIssue.stale => s.peerStale,
      PeerIssue.empty => s.peerEmpty,
      _ => s.cloudStorage,
    });
  }

  Future<void> _loadSaved({String? address, bool save = false}) async {
    final epoch = _epoch;
    try {
      final rows = await widget.store.addresses(address: address, save: save);
      if (mounted && _epoch == epoch) setState(() => _saved = rows);
    } catch (error) {
      if (_valid(epoch)) _error(error);
    }
  }

  Future<void> _discover() async {
    final epoch = _epoch;
    final s = context.l10n;
    if (_busy ||
        !await _confirm(context, s.peerDiscover, s.peerBroadcast, s.start) ||
        !_valid(epoch)) {
      return;
    }
    setState(() {
      _busy = true;
      _discovering = true;
    });
    try {
      final nearby = await widget.store.discover(approved: true);
      if (_valid(epoch)) setState(() => _nearby = nearby);
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (_valid(epoch)) setState(() => _busy = false);
    }
  }

  void _watch(LocalOffer offer, int epoch) {
    _timer = Timer(const Duration(seconds: 2), () async {
      if (!_valid(epoch) || _offer?.id != offer.id) return;
      try {
        final active = await widget.store.active(offer.id);
        if (!_valid(epoch) || _offer?.id != offer.id) return;
        if (active) {
          _watch(offer, epoch);
        } else {
          setState(() {
            _offer = null;
            _ended = true;
          });
        }
      } catch (error) {
        if (!_valid(epoch)) return;
        setState(_end);
        _error(error);
      }
    });
  }

  Future<void> _start() async {
    final epoch = _epoch;
    final store = widget.store;
    final s = context.l10n;
    if (_busy ||
        !await _confirm(context, s.peerSend, s.peerConsent, s.start) ||
        !_valid(epoch)) {
      return;
    }
    setState(() {
      _busy = true;
      _ended = false;
    });
    try {
      final offer = await store.start(approved: true);
      if (!_valid(epoch)) {
        await store.active(offer.id, stop: true);
        return;
      }
      setState(() => _offer = offer);
      _watch(offer, epoch);
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (_valid(epoch)) setState(() => _busy = false);
    }
  }

  Future<void> _receive() async {
    if (_busy) return;
    final store = widget.store;
    final epoch = _epoch;
    final s = context.l10n;
    final peer = _address.text.trim();
    final code = _code.text.trim();
    if (peer.isEmpty || code.isEmpty) {
      _error(PeerIssue.invalid);
      return;
    }
    if (!await _confirm(
          context,
          s.peerReceive,
          s.peerRequest(peer, widget.port.toString()),
          s.connect,
        ) ||
        !_valid(epoch)) {
      return;
    }
    _code.clear();
    setState(() => _busy = true);
    try {
      final preview = await store.receive(peer, code, approved: true);
      if (!_valid(epoch)) {
        if (preview.positions.isNotEmpty) {
          await store.finish(preview.id, const []);
        }
        return;
      }
      setState(() {
        _preview = preview;
        _selected.clear();
      });
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (_valid(epoch)) setState(() => _busy = false);
    }
  }

  Future<void> _apply(LocalPreview preview) async {
    final epoch = _epoch;
    final s = context.l10n;
    final ids = _selected.toList(growable: false);
    if (_busy ||
        ids.isEmpty ||
        !await _confirm(
          context,
          s.peerReview,
          s.peerApply(ids.length.toString()),
          s.apply,
        ) ||
        !_valid(epoch)) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.store.finish(preview.id, ids);
      if (!_valid(epoch)) return;
      widget.onChanged?.call();
      if (mounted) notify(context, s.peerSaved);
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (_valid(epoch)) {
        setState(() {
          _preview = null;
          _selected.clear();
          _busy = false;
        });
      }
    }
  }

  Widget _devices(List<String> rows, {required bool saved}) {
    final s = context.l10n;
    return ExpansionTile(
      title: Text(saved ? s.peerKnown : s.peerNearby),
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: !saved || rows.isNotEmpty,
      children: [
        if (rows.isEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(saved ? s.peerNoSaved : s.peerNone),
          ),
        for (final address in rows)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.devices_outlined),
            title: Text(address, textDirection: TextDirection.ltr),
            onTap: _busy
                ? null
                : () => setState(() {
                    _address.text = address;
                    _code.clear();
                  }),
            trailing: _bookmark(address),
          ),
      ],
    );
  }

  Widget _bookmark(String address) {
    final saved = _saved.contains(address);
    return IconButton(
      tooltip: saved ? context.l10n.peerForget : context.l10n.peerBookmark,
      icon: Icon(saved ? Icons.bookmark : Icons.bookmark_outline),
      onPressed: _busy || address.isEmpty
          ? null
          : () => _loadSaved(address: address, save: !saved),
    );
  }

  String _when(int ms) {
    if (ms == 0) return context.l10n.peerUnread;
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    final labels = MaterialLocalizations.of(context);
    return context.l10n.cloudStamp(
      labels.formatMediumDate(date),
      labels.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  Widget _review(LocalPreview preview) {
    final s = context.l10n;
    return _Section(s.peerReview, [
      Text(s.peerSkipped(preview.skipped.toString())),
      if (preview.positions.isEmpty)
        Text(s.peerNoMatch)
      else ...[
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * .5)
              .clamp(180.0, 460.0)
              .toDouble(),
          child: ListView.builder(
            primary: false,
            itemCount: preview.positions.length,
            itemBuilder: (_, i) {
              final p = preview.positions[i];
              return CheckboxListTile(
                key: ValueKey(p.id),
                contentPadding: EdgeInsets.zero,
                title: Text(
                  p.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  s.peerCompare(
                    s.cloudPosition(
                      p.currentChapter + 1,
                      (p.currentProgress * 100).round(),
                    ),
                    _when(p.currentTime),
                    s.cloudPosition(
                      p.incomingChapter + 1,
                      (p.incomingProgress * 100).round(),
                    ),
                    _when(p.incomingTime),
                  ),
                ),
                value: _selected.contains(p.id),
                onChanged: _busy
                    ? null
                    : (checked) => setState(() {
                        if (checked == true) {
                          _selected.add(p.id);
                        } else {
                          _selected.remove(p.id);
                        }
                      }),
              );
            },
          ),
        ),
      ],
      _Actions([
        TextButton(
          onPressed: _busy ? null : () => setState(_end),
          child: Text(s.cancel),
        ),
        if (preview.positions.isNotEmpty)
          FilledButton(
            onPressed: _busy || _selected.isEmpty
                ? null
                : () => _apply(preview),
            child: Text(s.peerSelected(_selected.length.toString())),
          ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_hidden) return _Section(s.peerTitle, [Text(s.peerPrivate)]);
    if (_preview case final preview?) return _review(preview);
    return _Section(s.peerTitle, [
      SegmentedButton<bool>(
        segments: [
          ButtonSegment(value: true, label: Text(s.peerSend)),
          ButtonSegment(value: false, label: Text(s.peerReceive)),
        ],
        selected: {_sending},
        showSelectedIcon: false,
        onSelectionChanged: _busy || _offer != null
            ? null
            : (choice) => setState(() {
                _end();
                _sending = choice.single;
              }),
      ),
      const SizedBox(height: Space.md),
      if (_busy) const LinearProgressIndicator(),
      if (_sending) ...[
        if (_offer case final offer?) ...[
          Text(s.peerSharing(offer.count.toString(), widget.port.toString())),
          if (offer.address case final ip?)
            Text(
              ip,
              textDirection: TextDirection.ltr,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          const SizedBox(height: Space.sm),
          Text(s.peerInvitation),
          Text(
            offer.code,
            textDirection: TextDirection.ltr,
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontFamily: 'monospace'),
          ),
          const SizedBox(height: Space.md),
          OutlinedButton.icon(
            onPressed: () => setState(_end),
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(s.stop),
          ),
        ] else ...[
          Text(_ended ? s.peerEnded : s.peerSendHint),
          const SizedBox(height: Space.sm),
          FilledButton.icon(
            onPressed: _busy ? null : _start,
            icon: const Icon(Icons.wifi_tethering),
            label: Text(s.start),
          ),
        ],
      ] else ...[
        _devices(_saved, saved: true),
        Text(s.peerDiscover, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: Space.sm),
        OutlinedButton.icon(
          onPressed: _busy ? null : _discover,
          icon: const Icon(Icons.sync),
          label: Text(_discovering ? s.refresh : s.start),
        ),
        if (_discovering) _devices(_nearby, saved: false),
        const SizedBox(height: Space.sm),
        Text(s.peerHint(widget.port.toString())),
        const SizedBox(height: Space.md),
        TextField(
          controller: _address,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() {
            _code.clear();
          }),
          decoration: InputDecoration(
            labelText: s.peerAddress,
            suffixIcon: _bookmark(_address.text.trim()),
          ),
        ),
        const SizedBox(height: Space.sm),
        TextField(
          controller: _code,
          enabled: !_busy,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          obscureText: true,
          maxLength: 22,
          decoration: InputDecoration(labelText: s.peerCode),
          onSubmitted: (_) => _receive(),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _receive,
          icon: const Icon(Icons.sync_alt),
          label: Text(s.connect),
        ),
      ],
    ], icon: Icons.devices);
  }
}
