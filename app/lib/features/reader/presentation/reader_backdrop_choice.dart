part of 'reader_backdrop.dart';

enum _Step {
  checking,
  ready,
  disclose,
  picking,
  preparing,
  preview,
  remove,
  removeDamaged,
  saving,
  failed,
}

class ReaderBackdropChoice extends StatefulWidget {
  const ReaderBackdropChoice({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  State<ReaderBackdropChoice> createState() => _ReaderBackdropChoiceState();
}

class _ReaderBackdropChoiceState extends _BackdropState<ReaderBackdropChoice> {
  @override
  ReadingPreferences get settings => widget.settings;
  _Step _step = _Step.checking;
  BackdropIssue? _issue;
  String? _revision;
  Uint8List? _preview;
  Completer<bool>? _return;
  bool _confirmReturn = false;

  @override
  void _clear() {
    super._clear();
    _step = _Step.ready;
    _preview = null;
    _return?.complete(false);
    _return = null;
    _confirmReturn = false;
    _issue = null;
  }

  BackdropIssue _issueOf(Object error) => switch (error) {
    BackdropFailure(:final issue) => issue,
    BackdropIssue issue => issue,
    _ => BackdropIssue.failed,
  };

  void _failed(int ticket, Object error) {
    if (!_current(ticket)) {
      if (!mounted || ticket != _generation) return;
      if (_access != _store?.access) {
        setState(() => _sync(force: true));
      } else if (_step == _Step.picking) {
        setState(_clear);
      }
      return;
    }
    setState(() {
      _clear();
      _step = _Step.failed;
      _issue = _issueOf(error);
    });
  }

  @override
  Future<void> _load(ReaderBackdropStore store, int ticket) async {
    _step = _Step.checking;
    _revision = null;
    try {
      final revision = await store.revision();
      if (!_current(ticket)) return;
      setState(() {
        _revision = revision;
        _step = _Step.ready;
      });
    } catch (error) {
      _failed(ticket, error);
    }
  }

  // An OS picker can temporarily background the app. Hold only the decision
  // to continue. A protected cover requires fresh approval on the same route.
  @override
  bool _keepPicker(bool covered) {
    if (_step != _Step.picking) return false;
    if (covered && _gate?.profile.protected == true) _confirmReturn = true;
    if (_active && !_confirmReturn && _return != null) _approveReturn();
    return true;
  }

  void _approveReturn() {
    _step = _Step.preparing;
    _return!.complete(true);
    _return = null;
  }

  Future<bool> _canPrepare(int ticket) async {
    if (!mounted || ticket != _generation || _route?.isCurrent == false) {
      return false;
    }
    if (!identical(settings.backdrop, _store) || _access != _store?.access) {
      setState(() => _sync(force: true));
      return false;
    }
    if (_step == _Step.preparing) return _current(ticket);
    if (_step != _Step.picking) return false;
    if (_current(ticket) && !_confirmReturn) {
      setState(() => _step = _Step.preparing);
      return true;
    }
    if (_return != null) return false;
    final decision = Completer<bool>();
    setState(() => _return = decision);
    return await decision.future && _current(ticket);
  }

  Future<void> _choose(int request, {bool consent = false}) async {
    if (!_current(request) ||
        _step != (consent ? _Step.disclose : _Step.ready)) {
      return;
    }
    if (_step == _Step.ready && _access == BackdropAccess.localServer) {
      setState(() => _step = _Step.disclose);
      return;
    }
    final ticket = ++_generation;
    setState(() => _step = _Step.picking);
    try {
      final candidate = await _store!.pickAndPrepare(
        canPrepare: () => _canPrepare(ticket),
      );
      if (!mounted || ticket != _generation) return;
      if (candidate == null) {
        setState(_clear);
        return;
      }
      if (!_current(ticket) || _step != _Step.preparing) return;
      final decoded = await _decode(candidate);
      if (!_current(ticket)) {
        decoded.dispose();
        return;
      }
      setState(() {
        _image = decoded;
        _preview = candidate;
        _step = _Step.preview;
      });
    } catch (error) {
      _failed(ticket, error);
    }
  }

  Future<void> _reviewRemoval(int request, String revision) async {
    if (!_current(request) || _step != _Step.ready || revision != _revision) {
      return;
    }
    final ticket = ++_generation;
    if (_hidden) {
      setState(() => _step = _Step.remove);
      return;
    }
    setState(() => _step = _Step.checking);
    try {
      final bytes = await _store!.read(revision);
      if (!_current(ticket)) return;
      final decoded = await _decode(bytes);
      if (!_current(ticket)) {
        decoded.dispose();
        return;
      }
      setState(() {
        _image = decoded;
        _step = _Step.remove;
      });
    } catch (error) {
      // Only a known owned revision may be removed without a readable image.
      final issue = _issueOf(error);
      if (_current(ticket) &&
          (issue == BackdropIssue.invalidImage ||
              issue == BackdropIssue.tooLarge)) {
        setState(() => _step = _Step.removeDamaged);
      } else {
        _failed(ticket, error);
      }
    }
  }

  Future<void> _commit(
    int ticket,
    String? revision,
    Uint8List? approved,
  ) async {
    if (!_current(ticket) ||
        revision != _revision ||
        !identical(approved, _preview)) {
      return;
    }
    final removing = _step == _Step.remove || _step == _Step.removeDamaged;
    if (approved == null
        ? !removing || revision == null
        : _step != _Step.preview) {
      return;
    }
    setState(() {
      _clear();
      _step = _Step.saving;
    });
    try {
      String? current;
      if (approved == null) {
        await _store!.remove(revision!);
      } else {
        current = await _store!.replace(revision, approved);
      }
      if (!_current(ticket)) return;
      setState(() {
        _revision = current;
        _step = _Step.ready;
      });
    } catch (error) {
      _failed(ticket, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final supported = _access != BackdropAccess.unavailable;
    if (!_active && supported) return const SizedBox.shrink();
    final ticket = _generation;
    final revision = _revision;
    final preview = _preview;
    final ready = supported && _step == _Step.ready;
    final resume = _step == _Step.picking && _return != null && _confirmReturn;
    final prompt = switch (_step) {
      _Step.disclose => labels.readerBackdropServer,
      _Step.picking when resume => labels.readerBackdropResume,
      _Step.preview => labels.readerBackdropPreview,
      _Step.remove => labels.readerBackdropConfirmRemove,
      _Step.removeDamaged => labels.readerBackdropDamaged,
      _ => null,
    };
    final problem = switch (_issue) {
      BackdropIssue.invalidImage ||
      BackdropIssue.tooLarge => labels.readerBackdropLimits(
        ReaderBackdropStore.maxBytes >> 20,
        ReaderBackdropStore.maxSide,
        ReaderBackdropStore.maxPixels,
      ),
      BackdropIssue.unavailable => labels.readerBackdropUnavailable,
      BackdropIssue.conflict => labels.readerBackdropConflict,
      BackdropIssue.failed => labels.readerBackdropFailed,
      null => null,
    };
    final busy = supported && !ready && prompt == null && problem == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (prompt != null || problem != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.md),
            child: Semantics(
              header: true,
              child: Text(
                labels.readerBackdropTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          )
        else
          ListTile(
            key: const Key('reader-backdrop-choice'),
            contentPadding: EdgeInsets.zero,
            enabled: ready,
            title: Text(labels.readerBackdropTitle),
            subtitle: Text(
              !supported
                  ? labels.readerBackdropUnavailable
                  : busy
                  ? labels.loading
                  : revision == null
                  ? labels.readerBackdropChoose
                  : labels.readerBackdropReplace,
            ),
            trailing: busy ? const Icon(Icons.hourglass_top_rounded) : null,
            onTap: ready ? () => _choose(ticket) : null,
          ),
        if (_hidden && supported) Text(labels.readerBackdropHidden),
        if (ready && revision != null)
          ListTile(
            key: const Key('reader-backdrop-remove'),
            contentPadding: EdgeInsets.zero,
            title: Text(labels.readerBackdropRemove),
            onTap: () => _reviewRemoval(ticket, revision),
          ),
        if (problem != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              problem,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const Key('reader-backdrop-retry'),
              onPressed: () {
                if (_current(ticket)) setState(() => _sync(force: true));
              },
              child: Text(labels.retry),
            ),
          ),
        ],
        if (prompt != null) ...[
          if (resume && _access == BackdropAccess.localServer)
            Text(labels.readerBackdropServer),
          if (_image != null && (preview != null || !_hidden))
            RawImage(
              key: Key(
                preview == null
                    ? 'reader-backdrop-current'
                    : 'reader-backdrop-preview',
              ),
              image: _image,
              height: 160,
              fit: BoxFit.contain,
            ),
          Semantics(liveRegion: true, child: Text(prompt)),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                key: const Key('reader-backdrop-cancel'),
                onPressed: () {
                  if (!_current(ticket)) return;
                  setState(() {
                    _generation++;
                    _clear();
                  });
                },
                child: Text(labels.cancel),
              ),
              if (_step == _Step.disclose || resume)
                FilledButton(
                  key: const Key('reader-backdrop-approve'),
                  onPressed: () {
                    if (!_current(ticket)) return;
                    if (resume && _return != null) {
                      setState(_approveReturn);
                    } else if (_step == _Step.disclose) {
                      unawaited(_choose(ticket, consent: true));
                    }
                  },
                  child: Text(
                    resume
                        ? labels.readerBackdropPrepare
                        : labels.readerBackdropPick,
                  ),
                )
              else
                FilledButton(
                  key: Key(
                    preview == null
                        ? 'reader-backdrop-confirm-remove'
                        : 'reader-backdrop-apply',
                  ),
                  onPressed: () => _commit(ticket, revision, preview),
                  child: Text(preview == null ? labels.remove : labels.apply),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
