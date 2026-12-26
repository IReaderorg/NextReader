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
  final _progress = ValueNotifier<PeerTransferProgress?>(null);
  Timer? _receiveTimer;
  PeerReceiveRequest? _pendingReceive;
  bool _receiving = false;
  bool _cancelling = false;
  bool _cancelFailed = false;
  bool _sending = false;
  bool _hidden = false;
  bool _busy = false;
  bool _ended = false;
  bool _discovering = false;
  bool _scanning = false;
  bool _savingAddress = false;
  bool _stopFailed = false;
  bool _applying = false;
  String? _sender;
  int _addressRevision = 0;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(_PeerControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store || widget.port != oldWidget.port) {
      _end(owner: oldWidget.store);
      _saved = const [];
      _address.clear();
      if (!_hidden) _loadSaved();
    }
  }

  bool _initial = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final private = ReadingScope.maybeOf(context)?.incognito ?? false;
    final hidden =
        private ||
        security?.sealed == true ||
        security?.session.adultLocked == true;
    final visible = ModalRoute.isCurrentOf(context) == true;
    if (hidden && !_hidden) {
      _end();
      _address.clear();
      _saved = const [];
    } else if (_receiving && !_cancelling && !visible) {
      _end();
    }
    final load = !hidden && (_initial || _hidden);
    _hidden = hidden;
    _initial = false;
    if (load) _loadSaved();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state != AppLifecycleState.resumed) {
      setState(() => _end());
    } else if (!_hidden) {
      _loadSaved();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _end();
    _progress.dispose();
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

  void _end({PeerStore? owner}) {
    _epoch++;
    _cancelReceive();
    _timer?.cancel();
    _timer = null;
    unawaited(_release(owner ?? widget.store, _offer?.id,
        _applying ? null : _preview?.id));
    _sender = null;
    _nearby = const [];
    _discovering = false;
    _scanning = false;
    _stopFailed = false;
    _applying = false;
    // A previous receive can still be releasing an unreviewed preview.
    // Keep the slot occupied until the operation has settled.
    _busy = _receiving;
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
    final revision = ++_addressRevision;
    final store = widget.store;
    try {
      final rows = await store.addresses(address: address, save: save);
      if (!mounted || _hidden || store != widget.store ||
          revision != _addressRevision) return;
      setState(() {
        _saved = rows;
        if (address != null && !save && _address.text.trim() == address) {
          _address.clear();
          _code.clear();
        }
      });
    } catch (error) {
      if (mounted && !_hidden && revision == _addressRevision) _error(error);
    }
  }

  bool _canProceed(int epoch) => _valid(epoch) && !_busy &&
      ModalRoute.isCurrentOf(context) == true;

  Future<void> _bookmarkChange(String address, bool saved) async {
    final epoch = _epoch;
    if (_savingAddress || !_canProceed(epoch)) return;
    final s = context.l10n;
    if (saved && !await _confirm(context, s.peerForget,
        '$address\n\n${s.libraryCareForgetPeer}', s.peerForget)) return;
    if (!_canProceed(epoch) || _savingAddress ||
        _saved.contains(address) != saved) return;
    setState(() => _savingAddress = true);
    try {
      await _loadSaved(address: address, save: !saved);
    } finally {
      if (mounted) setState(() => _savingAddress = false);
    }
  }

  Future<void> _discover() async {
    final epoch = _epoch;
    final s = context.l10n;
    if (_busy ||
        !await _confirm(context, s.peerDiscover, s.peerBroadcast, s.start) ||
        !_canProceed(epoch)) {
      return;
    }
    setState(() {
      _busy = true;
      _scanning = true;
      _discovering = false;
      _nearby = const [];
    });
    try {
      final nearby = await widget.store.discover(approved: true);
      if (_valid(epoch)) {
        setState(() {
          _nearby = nearby;
          _discovering = true;
        });
      }
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (_valid(epoch)) {
        setState(() {
          _busy = false;
          _scanning = false;
        });
      }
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
      } catch (_) {
        if (!_valid(epoch)) return;
        await _stop(offer);
      }
    });
  }

  Future<void> _stop(LocalOffer offer) async {
    if (_busy || _offer?.id != offer.id) return;
    final epoch = ++_epoch;
    _timer?.cancel();
    setState(() => _busy = true);
    var stopped = false;
    try {
      stopped = !await widget.store.active(offer.id, stop: true);
    } catch (_) {
      // Keep the handle for an explicit retry. Never redisplay its code.
    }
    if (!_valid(epoch)) return;
    setState(() {
      _busy = false;
      _stopFailed = !stopped;
      if (stopped) _offer = null;
    });
  }

  Future<void> _start() async {
    final epoch = _epoch;
    final store = widget.store;
    final s = context.l10n;
    if (_busy ||
        !await _confirm(context, s.peerSend, s.peerConsent, s.start) ||
        !_canProceed(epoch)) {
      return;
    }
    setState(() {
      _busy = true;
      _ended = false;
    });
    try {
      final offer = await store.start(approved: true);
      if (!_valid(epoch) || ModalRoute.isCurrentOf(context) != true) {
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

  void _pollReceive(PeerReceiveRequest request, int epoch) {
    bool active() => _valid(epoch) && !_cancelling &&
        identical(_pendingReceive?.result, request.result);
    _receiveTimer = Timer(const Duration(milliseconds: 330), () async {
      if (!active()) return;
      try {
        final value = await request.progress();
        if (active() && value != null) _progress.value = value;
      } catch (_) {
        // A missing progress sample says nothing about the final preview.
      }
      if (active()) _pollReceive(request, epoch);
    });
  }

  void _cancelReceive() {
    if (!_receiving || _cancelling) return;
    _cancelling = true;
    _receiveTimer?.cancel();
    final request = _pendingReceive;
    if (request != null) unawaited(_stopRequest(request));
  }

  Future<void> _stopRequest(PeerReceiveRequest request) async {
    try {
      await Future<void>.sync(request.cancel);
    } catch (_) {
      if (mounted && identical(_pendingReceive?.result, request.result)) {
        setState(() => _cancelFailed = true);
      }
    }
  }

  Future<void> _receive() async {
    if (_busy) return;
    final store = widget.store;
    final epoch = _epoch;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        _valid(epoch) &&
        security?.coverSession == session &&
        security?.sealed != true &&
        security?.session.adultLocked != true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        ReadingScope.maybeOf(context)?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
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
          s.peerRequest('\u2066$peer\u2069', widget.port.toString()),
          s.connect,
        ) ||
        !current() || _busy || _address.text.trim() != peer ||
        _code.text.trim() != code) {
      return;
    }
    _code.clear();
    _progress.value = null;
    setState(() {
      _busy = true;
      _receiving = true;
      _cancelling = _cancelFailed = false;
      _sender = peer;
    });
    try {
      final request = _pendingReceive = store is CancellablePeerStore
          ? store.receiveRequest(peer, code, approved: true)
          : null;
      if (request != null) _pollReceive(request, epoch);
      final preview = await (request?.result ??
          store.receive(peer, code, approved: true));
      _receiveTimer?.cancel();
      _pendingReceive = null;
      if (preview == null || _cancelling || !current()) {
        if (preview != null && preview.id.isNotEmpty) {
          await _release(store, null, preview.id);
        }
        if (mounted && current()) notify(context, context.l10n.cancelled);
        return;
      }
      setState(() {
        _preview = preview;
        _selected.clear();
      });
    } catch (error) {
      if (current()) _error(error);
    } finally {
      _receiveTimer?.cancel();
      _receiveTimer = null;
      _pendingReceive = null;
      if (mounted) {
        setState(() {
          _busy = _receiving = _cancelling = _cancelFailed = false;
          if (_preview == null) _sender = null;
        });
      }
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
          '${_sender ?? ''}\n\n${s.peerApply(s.formatNumber(ids.length))}',
          s.apply,
        ) ||
        !_canProceed(epoch) || _preview?.id != preview.id ||
        ids.length != _selected.length || !_selected.containsAll(ids)) {
      return;
    }
    setState(() {
      _busy = true;
      _applying = true;
    });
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
          _sender = null;
          _applying = false;
          _selected.clear();
          _busy = false;
        });
      }
    }
  }

  Widget _receiveStatus() {
    final s = context.l10n;
    final status = _cancelFailed
        ? s.peerCancelFailed
        : _cancelling
        ? s.peerStopping
        : s.peerReceiving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_cancelling && _pendingReceive != null)
          OutlinedButton.icon(
            onPressed: () => setState(_cancelReceive),
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(s.cancel),
          ),
        Semantics(liveRegion: true, child: Text(status)),
        if (_sender case final sender?)
          Text(sender, textDirection: TextDirection.ltr),
        const SizedBox(height: Space.sm),
        ValueListenableBuilder<PeerTransferProgress?>(
          valueListenable: _progress,
          builder: (context, progress, _) {
            final received = progress?.received ?? 0;
            final total = progress?.total ?? 0;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LinearProgressIndicator(
                  semanticsLabel: status,
                  value: total > 0 && !_cancelling
                      ? (received / total).clamp(0.0, 1.0).toDouble()
                      : null,
                ),
                if (!_cancelling && (received > 0 || total > 0))
                  Text(total > 0
                      ? s.cloudTransferOf(received, total)
                      : s.cloudTransfer(received)),
              ],
            );
          },
        ),
      ],
    );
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
            selected: _address.text.trim() == address,
            leading: Icon(_address.text.trim() == address
                ? Icons.check_circle_outline
                : Icons.devices_outlined),
            title: Text(address, textDirection: TextDirection.ltr),
            onTap: _busy
                ? null
                : () => setState(() {
                    if (_address.text.trim() != address) _code.clear();
                    _address.text = address;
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
      onPressed: _busy || _savingAddress || address.isEmpty
          ? null
          : () => _bookmarkChange(address, saved),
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
      Text(s.peerReceive, style: Theme.of(context).textTheme.titleMedium),
      if (_sender case final sender?)
        Text(sender, textDirection: TextDirection.ltr),
      Text(s.peerSkipped(s.formatNumber(preview.skipped))),
      if (_applying) LinearProgressIndicator(semanticsLabel: s.apply),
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
            child: Text(s.peerSelected(s.formatNumber(_selected.length))),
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
        direction: MediaQuery.textScalerOf(context).scale(16) > 22 ||
                MediaQuery.sizeOf(context).width < 360
            ? Axis.vertical
            : Axis.horizontal,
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
      if (_busy && !_receiving)
        LinearProgressIndicator(
          semanticsLabel: _sending
              ? (_offer == null ? s.peerSend : s.stop)
              : (_scanning ? s.peerDiscover : s.peerReceive),
        ),
      if (_sending) ...[
        if (_offer case final offer?) ...[
          if (_stopFailed)
            Semantics(liveRegion: true, child: Text(s.libraryCareStopFailed))
          else if (!_busy) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                s.peerSharing(s.formatNumber(offer.count), widget.port.toString()),
              ),
            ),
            if (offer.address case final ip?) ...[
              Text(s.peerAddress),
              Text(
                ip,
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ],
            const SizedBox(height: Space.sm),
            Text(s.peerInvitation),
            Text(
              offer.code,
              textDirection: TextDirection.ltr,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontFamily: 'monospace'),
            ),
            const SizedBox(height: Space.md),
          ],
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _stop(offer),
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(s.stop),
          ),
        ] else ...[
          Semantics(liveRegion: true, child: Text(_ended ? s.peerEnded : s.peerSendHint)),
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
        if (_receiving)
          _receiveStatus()
        else
          FilledButton.icon(
            onPressed: _busy ? null : _receive,
            icon: const Icon(Icons.sync_alt),
            label: Text(s.connect),
          ),
      ],
    ], icon: Icons.devices);
  }
}
