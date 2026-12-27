part of 'sync_backup_page.dart';

class _PeerControls extends StatefulWidget {
  const _PeerControls({
    super.key,
    required this.store,
    required this.port,
    required this.reviewScope,
    this.onChanged,
  });
  final PeerStore store;
  final int port;
  final Object reviewScope;
  final VoidCallback? onChanged;

  @override
  State<_PeerControls> createState() => _PeerControlsState();
}

class _PeerControlsState extends State<_PeerControls>
    with WidgetsBindingObserver {
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _selected = <String>{};
  final _query = TextEditingController();
  Timer? _filterTimer;
  String _search = '';
  bool _earlierOnly = false, _selectedOnly = false, _chapterOnly = false;
  Object get _positionFilters =>
      (_search, _earlierOnly, _selectedOnly, _chapterOnly);
  Object? _reviewScope;
  ModalRoute<dynamic>? _approval;
  Object? _prompt;
  Object? _ownerSession;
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
    if (!identical(widget.store, oldWidget.store) ||
        widget.port != oldWidget.port) {
      _end(owner: oldWidget.store);
      _saved = const [];
      _address.clear();
      if (!_hidden) _loadSaved();
    } else if (widget.reviewScope != oldWidget.reviewScope &&
        (_preview != null ||
            _receiving ||
            _offer != null ||
            _prompt != null ||
            (_sending && _busy))) {
      // The positions on the local side of this comparison were replaced.
      // Discard the old handle without applying any selected entries.
      _end();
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
    final session = _session();
    final changed = !_initial && _ownerSession != session;
    _ownerSession = session;
    if ((hidden && !_hidden) || changed) {
      _end();
      _address.clear();
      _saved = const [];
    } else if (!visible &&
        ((_receiving && !_cancelling) ||
            (_sending && (_busy || _offer != null)) ||
            _scanning)) {
      _end();
    }
    final load = !hidden && (_initial || _hidden || changed);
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
    _query.dispose();
    _progress.dispose();
    _code.dispose();
    _address.dispose();
    super.dispose();
  }

  bool get _foreground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  bool _valid(int epoch) => mounted && epoch == _epoch && !_hidden;

  Object _session() {
    final security = SecurityScope.maybeOf(context);
    return (security, security?.coverSession, ReadingScope.maybeOf(context));
  }

  bool _reviewCurrent(LocalPreview preview) {
    if (!mounted ||
        !_foreground ||
        _hidden ||
        _preview?.id != preview.id ||
        !identical(_preview?.positions, preview.positions) ||
        _reviewScope != _session()) {
      return false;
    }
    final security = SecurityScope.maybeOf(context);
    return security?.sealed != true &&
        security?.session.adultLocked != true &&
        ReadingScope.maybeOf(context)?.incognito != true;
  }

  void _clearReview() {
    _prompt = null;
    final dialog = _approval;
    _approval = null;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
    _filterTimer?.cancel();
    _filterTimer = null;
    _query.clear();
    _search = '';
    _earlierOnly = _selectedOnly = _chapterOnly = false;
    _reviewScope = null;
    _preview = null;
    _selected.clear();
  }

  Future<void> _release(PeerStore store, String? offer, String? preview) async {
    try {
      if (offer != null) await store.active(offer, stop: true);
      if (preview != null && preview.isNotEmpty) {
        await store.finish(preview, const []);
      }
    } catch (_) {
      // Both handles expire in the engine, including on an interrupted close.
    }
  }

  void _end({PeerStore? owner}) {
    _epoch++;
    _cancelReceive();
    _timer?.cancel();
    _timer = null;
    unawaited(
      _release(
        owner ?? widget.store,
        _offer?.id,
        _applying ? null : _preview?.id,
      ),
    );
    _sender = null;
    _nearby = const [];
    _discovering = false;
    _scanning = false;
    _stopFailed = false;
    // A receive may still be releasing a handle. An approved apply cannot
    // be withdrawn here. Keep both slots occupied until their calls settle.
    _busy = _receiving || _applying;
    _offer = null;
    _clearReview();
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
    final session = _session();
    bool current() =>
        mounted &&
        _foreground &&
        !_hidden &&
        identical(store, widget.store) &&
        revision == _addressRevision &&
        session == _session();
    try {
      final rows = await store.addresses(address: address, save: save);
      if (!current()) return;
      setState(() {
        _saved = rows;
        if (address != null && !save && _address.text.trim() == address) {
          _address.clear();
          _code.clear();
        }
      });
    } catch (error) {
      if (current()) _error(error);
    }
  }

  bool _canProceed(int epoch) =>
      _valid(epoch) &&
      _foreground &&
      !_busy &&
      _prompt == null &&
      ModalRoute.isCurrentOf(context) == true &&
      _ownerSession == _session() &&
      SecurityScope.maybeOf(context)?.sealed != true &&
      SecurityScope.maybeOf(context)?.session.adultLocked != true &&
      ReadingScope.maybeOf(context)?.incognito != true;

  Future<bool> _ask(String title, String detail, String action) async {
    final epoch = _epoch;
    if (!_canProceed(epoch)) return false;
    final token = _prompt = Object();
    var covered = false;
    try {
      final approved = await _confirm(
        context,
        title,
        detail,
        action,
        onRoute: (route) {
          if (!route.isCurrent) covered = true;
          if (covered || !_valid(epoch) || !identical(token, _prompt)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route.isActive) route.navigator?.removeRoute(route);
            });
            return;
          }
          _approval = route;
        },
      );
      return approved && !covered && _valid(epoch) && identical(token, _prompt);
    } finally {
      if (identical(token, _prompt)) {
        _prompt = null;
        _approval = null;
      }
    }
  }

  Future<void> _bookmarkChange(String address, bool saved) async {
    final epoch = _epoch;
    if (_savingAddress || !_canProceed(epoch)) return;
    final s = context.l10n;
    if (saved &&
        !await _ask(
          s.peerForget,
          '$address\n\n${s.libraryCareForgetPeer}',
          s.peerForget,
        )) {
      return;
    }
    if (!_canProceed(epoch) ||
        _savingAddress ||
        _saved.contains(address) != saved) {
      return;
    }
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
    if (_sending ||
        _preview != null ||
        !await _ask(s.peerDiscover, s.peerBroadcast, s.start) ||
        !_canProceed(epoch) ||
        _sending ||
        _preview != null) {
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
    if (!_sending ||
        _offer != null ||
        !await _ask(s.peerSend, s.peerConsent, s.start) ||
        !_canProceed(epoch) ||
        !_sending ||
        _offer != null) {
      return;
    }
    setState(() {
      _busy = true;
      _ended = false;
    });
    try {
      final offer = await store.start(approved: true);
      if (!mounted ||
          !_valid(epoch) ||
          ModalRoute.isCurrentOf(context) != true) {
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
    bool active() =>
        _valid(epoch) &&
        !_cancelling &&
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
    if (_sending || _preview != null || !_canProceed(_epoch)) return;
    final store = widget.store;
    final epoch = _epoch;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool current() =>
        _valid(epoch) &&
        security?.coverSession == session &&
        security?.sealed != true &&
        security?.session.adultLocked != true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        reading?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
    final s = context.l10n;
    final peer = _address.text.trim();
    final code = _code.text.trim();
    if (peer.isEmpty || code.isEmpty) {
      _error(PeerIssue.invalid);
      return;
    }
    if (!await _ask(
          s.peerReceive,
          s.peerRequest('\u2066$peer\u2069', widget.port.toString()),
          s.connect,
        ) ||
        !current() ||
        _busy ||
        _sending ||
        _preview != null ||
        _address.text.trim() != peer ||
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
      final preview =
          await (request?.result ?? store.receive(peer, code, approved: true));
      _receiveTimer?.cancel();
      _pendingReceive = null;
      if (preview == null || _cancelling || !current()) {
        if (preview != null && preview.id.isNotEmpty) {
          await _release(store, null, preview.id);
        }
        if (mounted && current()) notify(context, context.l10n.cancelled);
        return;
      }
      if (preview.id.isEmpty && preview.positions.isNotEmpty) {
        _error(PeerIssue.stale);
        return;
      }
      setState(() {
        _preview = (
          id: preview.id,
          positions: List<PeerChange>.unmodifiable(preview.positions),
          skipped: preview.skipped,
        );
        _reviewScope = _session();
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

  Future<void> _apply(LocalPreview preview, Set<String> hidden) async {
    final epoch = _epoch;
    if (!_canProceed(epoch) ||
        !_reviewCurrent(preview) ||
        _filterTimer != null ||
        _selected.isEmpty) {
      return;
    }
    final sender = _sender;
    if (sender == null || sender.isEmpty) return;
    final store = widget.store;
    final page = ModalRoute.of(context);
    // Review the full selection in its original order, including hidden rows.
    final rows = [
      for (final (index, change) in preview.positions.indexed)
        if (_selected.contains(change.id)) (index, change),
    ];
    final ids = List<String>.unmodifiable(rows.map((row) => row.$2.id));
    bool current() =>
        _valid(epoch) &&
        page?.isActive == true &&
        identical(store, widget.store) &&
        sender == _sender &&
        _reviewCurrent(preview) &&
        ids.length == _selected.length &&
        _selected.containsAll(ids);
    if (ids.isEmpty || ids.toSet().length != ids.length || !current()) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final route = ModalRoute.of<bool>(dialog)!;
        final security = SecurityScope.maybeOf(dialog);
        if (!route.isCurrent ||
            !current() ||
            security?.sealed == true ||
            security?.session.adultLocked == true ||
            ReadingScope.maybeOf(dialog)?.incognito == true) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route.isActive) route.navigator?.removeRoute(route);
          });
          return const SizedBox.shrink();
        }
        _approval = route;
        return _positionApproval(dialog, rows, hidden, sender, () {
          if (route.isCurrent && identical(_approval, route) && current()) {
            Navigator.pop(dialog, true);
          }
        });
      },
    );
    if (!_valid(epoch)) return;
    _approval = null;
    if (approved != true || !current() || page?.isCurrent != true) {
      setState(() => _busy = false);
      return;
    }
    setState(() {
      _applying = true;
    });
    try {
      await store.finish(preview.id, ids);
      if (!current()) return;
      widget.onChanged?.call();
      if (mounted && page?.isCurrent == true) {
        notify(context, context.l10n.peerSaved);
      }
    } catch (error) {
      if (_valid(epoch)) _error(error);
    } finally {
      if (mounted) {
        setState(() {
          if (epoch == _epoch) {
            _clearReview();
            _sender = null;
          }
          _applying = false;
          _busy = _receiving;
        });
      }
    }
  }

  Widget _receiveStatus() {
    final s = context.l10n;
    final request = _pendingReceive;
    final status = _cancelFailed
        ? s.peerCancelFailed
        : _cancelling
        ? s.peerStopping
        : s.peerReceiving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_cancelling && request != null)
          OutlinedButton.icon(
            onPressed: () {
              if (mounted &&
                  identical(_pendingReceive?.result, request.result)) {
                setState(_cancelReceive);
              }
            },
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
                  Text(
                    total > 0
                        ? s.cloudTransferOf(received, total)
                        : s.cloudTransfer(received),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _devices(List<String> rows, {required bool saved}) {
    final s = context.l10n;
    final epoch = _epoch;
    bool current() =>
        _canProceed(epoch) &&
        !_sending &&
        identical(rows, saved ? _saved : _nearby);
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
            leading: Icon(
              _address.text.trim() == address
                  ? Icons.check_circle_outline
                  : Icons.devices_outlined,
            ),
            title: Text(address, textDirection: TextDirection.ltr),
            onTap: _busy
                ? null
                : () {
                    if (!current()) return;
                    setState(() {
                      if (_address.text.trim() != address) _code.clear();
                      _address.text = address;
                    });
                  },
            trailing: _bookmark(address, current: current),
          ),
      ],
    );
  }

  Widget _bookmark(String address, {bool Function()? current}) {
    final saved = _saved.contains(address);
    return IconButton(
      tooltip: saved ? context.l10n.peerForget : context.l10n.peerBookmark,
      icon: Icon(saved ? Icons.bookmark : Icons.bookmark_outline),
      onPressed: _busy || _savingAddress || address.isEmpty
          ? null
          : () {
              if (!mounted ||
                  !(current?.call() ?? _address.text.trim() == address)) {
                return;
              }
              unawaited(_bookmarkChange(address, saved));
            },
    );
  }

  String _when(BuildContext context, int ms) {
    if (ms == 0) return context.l10n.peerUnread;
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    final labels = MaterialLocalizations.of(context);
    return context.l10n.cloudStamp(
      labels.formatShortDate(date),
      labels.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  // A more recent reading time can still move a book backward.
  int _direction(PeerChange p) {
    if (p.incomingChapter != p.currentChapter) {
      return p.incomingChapter.compareTo(p.currentChapter);
    }
    if (p.incomingProgress > p.currentProgress) return 1;
    if (p.incomingProgress < p.currentProgress) return -1;
    return 0;
  }

  Widget _position(
    BuildContext context,
    int index,
    PeerChange p, {
    bool reviewing = false,
    bool outsideFilters = false,
    ValueChanged<bool?>? onChanged,
  }) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final title = Text(p.title.trim().isEmpty ? s.unknown : p.title);
    final direction = _direction(p);
    final sameChapter = p.incomingChapter == p.currentChapter;
    final local = (p.currentProgress * 100).round();
    final incoming = (p.incomingProgress * 100).round();
    final status = direction < 0
        ? s.libraryCarePeerEarlier
        : direction > 0
        ? s.libraryCarePeerForward
        : s.libraryCarePeerSamePosition;
    final detail = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.communityPair(
            s.libraryCarePreviewNumber(index + 1),
            sameChapter
                ? s.libraryCarePeerSameChapter
                : s.libraryCarePeerChapterChange,
          ),
        ),
        if (outsideFilters) Text(s.libraryCarePeerOutsideFilters),
        const SizedBox(height: Space.xs),
        Text(
          s.cloudLocalPosition(s.cloudPosition(p.currentChapter + 1, local)),
          style: theme.textTheme.labelLarge,
        ),
        Text(_when(context, p.currentTime)),
        const SizedBox(height: Space.xs),
        Text(
          s.communityPair(
            s.libraryCarePeerIncoming,
            s.cloudPosition(p.incomingChapter + 1, incoming),
          ),
          style: theme.textTheme.labelLarge,
        ),
        Text(_when(context, p.incomingTime)),
        const SizedBox(height: Space.xs),
        Text(
          status,
          style: theme.textTheme.labelLarge?.copyWith(
            color: direction < 0 ? theme.colorScheme.error : null,
          ),
        ),
        if (sameChapter && local == incoming && direction != 0)
          Text(s.libraryCarePeerRounded),
      ],
    );
    if (reviewing) {
      return ListTile(title: title, subtitle: detail);
    }
    return CheckboxListTile(
      key: ValueKey(index),
      contentPadding: EdgeInsets.zero,
      title: title,
      subtitle: detail,
      value: _selected.contains(p.id),
      onChanged: onChanged,
    );
  }

  Widget _positionApproval(
    BuildContext dialog,
    List<(int, PeerChange)> rows,
    Set<String> hidden,
    String sender,
    VoidCallback approve,
  ) {
    final s = dialog.l10n;
    final count = s.formatNumber(rows.length);
    final earlier = rows.where((row) => _direction(row.$2) < 0).length;
    return Dialog.fullscreen(
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    itemCount: rows.length + 1,
                    itemBuilder: (context, index) {
                      if (index > 0) {
                        final (number, position) = rows[index - 1];
                        return _position(
                          context,
                          number,
                          position,
                          reviewing: true,
                          outsideFilters: hidden.contains(position.id),
                        );
                      }
                      return Padding(
                        padding: const EdgeInsets.all(Space.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                s.peerReview,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                            Text(sender, textDirection: TextDirection.ltr),
                            const SizedBox(height: Space.md),
                            Text(s.peerApply(count)),
                            if (hidden.isNotEmpty)
                              Text(s.libraryCarePeerHidden(hidden.length)),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(dialog).height * .4,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.all(Space.sm),
                    child: _Actions([
                      if (earlier > 0)
                        Text(
                          s.libraryCarePeerEarlierCount(earlier),
                          style: TextStyle(
                            color: Theme.of(dialog).colorScheme.error,
                          ),
                        ),
                      TextButton(
                        autofocus: true,
                        onPressed: () {
                          if (ModalRoute.isCurrentOf(dialog) == true) {
                            Navigator.pop(dialog, false);
                          }
                        },
                        child: Text(s.cancel),
                      ),
                      FilledButton(
                        onPressed: approve,
                        child: Text(s.peerSelected(count)),
                      ),
                    ]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _filterPositions(LocalPreview preview, {bool immediate = false}) {
    if (_busy || !_reviewCurrent(preview)) return;
    _filterTimer?.cancel();
    void filter() {
      if (!_reviewCurrent(preview)) return;
      setState(() {
        _filterTimer = null;
        _search = _query.text.trim().toLowerCase();
      });
    }

    if (immediate ||
        _query.text.trim().isEmpty ||
        preview.positions.length < 80) {
      filter();
    } else {
      setState(
        () => _filterTimer = Timer(const Duration(milliseconds: 200), filter),
      );
    }
  }

  Widget _review(LocalPreview preview) {
    final s = context.l10n;
    final positions = preview.positions;
    void cancel() {
      if (!_busy &&
          _reviewCurrent(preview) &&
          ModalRoute.isCurrentOf(context) == true) {
        setState(_end);
      }
    }

    // One checkbox must address exactly one row in the bounded peer preview.
    const maxPositions = 500;
    if (positions.length > maxPositions ||
        positions.map((p) => p.id).toSet().length != positions.length ||
        positions.any((p) => p.id.isEmpty)) {
      return _Section(s.peerReview, [
        Text(positions.length > maxPositions ? s.peerLimit : s.peerStale),
        TextButton(onPressed: _busy ? null : cancel, child: Text(s.cancel)),
      ]);
    }
    final waiting = _filterTimer != null;
    final listHeight = (MediaQuery.sizeOf(context).height * .5)
        .clamp(180.0, 460.0)
        .toDouble();
    final rows = <int>[];
    final addLater = <String>[];
    final clearLater = <String>[];
    final addNewer = <String>[];
    final keepLocal = <String>[];
    // A replacement selection may have the same size. Bind row and bulk
    // actions to the membership displayed with this exact preview.
    final selection = Set<String>.of(_selected);
    final hidden = Set<String>.of(selection);
    var chapterChanges = 0;
    var earlier = 0;
    var visibleRewinds = 0;
    for (final (index, p) in positions.indexed) {
      final selected = selection.contains(p.id);
      if ((_selectedOnly && !selected) ||
          (_search.isNotEmpty && !p.title.toLowerCase().contains(_search))) {
        continue;
      }
      final direction = _direction(p);
      final chapter = p.incomingChapter != p.currentChapter;
      if (chapter && (!_earlierOnly || direction < 0)) chapterChanges++;
      if (direction < 0 && (!_chapterOnly || chapter)) earlier++;
      if (waiting ||
          (_earlierOnly && direction >= 0) ||
          (_chapterOnly && !chapter)) {
        continue;
      }
      rows.add(index);
      if (selected) hidden.remove(p.id);
      if (selected && direction < 0) visibleRewinds++;
      if (direction > 0) (selected ? clearLater : addLater).add(p.id);
      if (p.incomingTime > p.currentTime) {
        if (!selected) addNewer.add(p.id);
      } else if (selected) {
        keepLocal.add(p.id);
      }
    }
    final hiddenEarlier = waiting || hidden.isEmpty
        ? 0
        : positions
              .where((p) => hidden.contains(p.id) && _direction(p) < 0)
              .length;
    final filter = _positionFilters;
    bool editable() =>
        !_busy &&
        _filterTimer == null &&
        _reviewCurrent(preview) &&
        ModalRoute.isCurrentOf(context) == true &&
        filter == _positionFilters &&
        selection.length == _selected.length &&
        _selected.containsAll(selection) &&
        _query.text.trim().toLowerCase() == _search;
    void resetFilters({bool selectedOnly = false}) {
      if (!editable()) return;
      FocusScope.of(context).unfocus();
      _query.clear();
      setState(() {
        _search = '';
        _earlierOnly = _chapterOnly = false;
        _selectedOnly = selectedOnly;
      });
    }

    return _Section(s.peerReview, [
      Text(s.peerReceive, style: Theme.of(context).textTheme.titleMedium),
      if (_sender case final sender?)
        Text(sender, textDirection: TextDirection.ltr),
      Text(s.peerSkipped(s.formatNumber(preview.skipped))),
      if (_applying) LinearProgressIndicator(semanticsLabel: s.apply),
      if (positions.isEmpty)
        Text(s.peerNoMatch)
      else ...[
        if (positions.length > 1) ...[
          const SizedBox(height: Space.md),
          TextField(
            controller: _query,
            enabled: !_busy,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            onChanged: (_) => _filterPositions(preview),
            onSubmitted: (_) => _filterPositions(preview, immediate: true),
            decoration: InputDecoration(
              labelText: s.comparisonQuery,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: s.clearSearch,
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        if (_busy ||
                            !_reviewCurrent(preview) ||
                            ModalRoute.isCurrentOf(context) != true) {
                          return;
                        }
                        _query.clear();
                        _filterPositions(preview, immediate: true);
                      },
                    ),
            ),
          ),
        ],
        if (positions.length > 1)
          _Actions([
            if (chapterChanges > 0 || _chapterOnly)
              FilterChip(
                label: Text(
                  s.communityPair(
                    s.libraryCarePeerChapterChange,
                    s.formatNumber(chapterChanges),
                  ),
                ),
                selected: _chapterOnly,
                onSelected: _busy || waiting
                    ? null
                    : (value) {
                        if (editable()) setState(() => _chapterOnly = value);
                      },
              ),
            if (earlier > 0 || _earlierOnly)
              FilterChip(
                label: Text(s.libraryCarePeerEarlierCount(earlier)),
                selected: _earlierOnly,
                onSelected: _busy || waiting
                    ? null
                    : (value) {
                        if (editable()) setState(() => _earlierOnly = value);
                      },
              ),
            if (_selectedOnly || _selected.isNotEmpty)
              FilterChip(
                label: Text(s.libraryCareSelectedBooks),
                selected: _selectedOnly,
                onSelected: _busy || waiting
                    ? null
                    : (value) {
                        if (!editable()) return;
                        FocusScope.of(context).unfocus();
                        setState(() => _selectedOnly = value);
                      },
              ),
            if (_search.isNotEmpty ||
                _chapterOnly ||
                _earlierOnly ||
                _selectedOnly)
              TextButton(
                onPressed: _busy || waiting ? null : () => resetFilters(),
                child: Text(s.clearFilters),
              ),
          ]),
        if (waiting)
          SizedBox(
            height: listHeight,
            child: Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(semanticsLabel: s.comparisonQuery),
            ),
          )
        else if (rows.isEmpty)
          Semantics(liveRegion: true, child: Text(s.noMatchesFound))
        else
          SizedBox(
            height: listHeight,
            child: ListView.builder(
              key: ValueKey(filter),
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: rows.length,
              itemBuilder: (context, i) {
                final index = rows[i];
                final p = positions[index];
                return _position(
                  context,
                  index,
                  p,
                  onChanged: _busy
                      ? null
                      : (checked) {
                          if (!editable()) return;
                          setState(() {
                            if (checked == true) {
                              _selected.add(p.id);
                            } else {
                              _selected.remove(p.id);
                            }
                          });
                        },
                );
              },
            ),
          ),
        if (!waiting)
          Semantics(
            liveRegion: true,
            child: Text(
              [
                s.bookFlowSelectionScope(_selected.length, rows.length),
                if (visibleRewinds + hiddenEarlier > 0)
                  s.peerSelectedRewinds(visibleRewinds + hiddenEarlier),
                if (hidden.isNotEmpty) s.libraryCarePeerHidden(hidden.length),
                if (hiddenEarlier > 0)
                  s.libraryCarePeerHiddenEarlier(hiddenEarlier),
              ].join('\n'),
            ),
          ),
        if (!waiting && rows.isNotEmpty) Text(s.peerLatestHint),
        if (!waiting && (hidden.isNotEmpty || rows.isNotEmpty))
          _Actions([
            if (rows.isNotEmpty)
              TextButton(
                onPressed: _busy || (addNewer.isEmpty && keepLocal.isEmpty)
                    ? null
                    : () {
                        if (!editable()) return;
                        setState(() {
                          _selected
                            ..removeAll(keepLocal)
                            ..addAll(addNewer);
                        });
                      },
                child: Text(s.peerSelectLatest),
              ),
            if (hidden.isNotEmpty) ...[
              TextButton(
                onPressed: _busy
                    ? null
                    : () => resetFilters(selectedOnly: true),
                child: Text(s.libraryCarePeerRevealSelected),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        if (editable()) {
                          setState(() => _selected.removeAll(hidden));
                        }
                      },
                child: Text(s.libraryCarePeerDeselectHidden(hidden.length)),
              ),
            ],
            if (positions.length > 1 && addLater.isNotEmpty)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        if (editable()) {
                          setState(() => _selected.addAll(addLater));
                        }
                      },
                child: Text(s.libraryCarePeerSelectLater(addLater.length)),
              ),
            if (positions.length > 1 && clearLater.isNotEmpty)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        if (editable()) {
                          setState(() => _selected.removeAll(clearLater));
                        }
                      },
                child: Text(s.libraryCarePeerClearLater(clearLater.length)),
              ),
          ]),
      ],
      _Actions([
        TextButton(onPressed: _busy ? null : cancel, child: Text(s.cancel)),
        if (preview.positions.isNotEmpty)
          FilledButton(
            onPressed: _busy || waiting || _selected.isEmpty
                ? null
                : () {
                    if (editable()) _apply(preview, hidden);
                  },
            child: Text(s.recoveryReviewSelection),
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
        direction:
            MediaQuery.textScalerOf(context).scale(16) > 22 ||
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
          semanticsLabel: _applying
              ? s.apply
              : _sending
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
                s.peerSharing(
                  s.formatNumber(offer.count),
                  widget.port.toString(),
                ),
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
          Semantics(
            liveRegion: true,
            child: Text(_ended ? s.peerEnded : s.peerSendHint),
          ),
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
