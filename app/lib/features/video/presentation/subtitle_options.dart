part of 'subtitle_controls.dart';

enum _SubtitleNotice { empty, unavailable }

// Keep the lookup on the sheet. A list tile can be recycled while the user
// scrolls, or replaced when the decoder reports a change to the active track.
class _SubtitlePanelState extends State<SubtitlePanel>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  List<String>? _embedded;
  int? _listedTracks;
  int _namesRequest = 0;
  bool _readingNames = false;
  bool _refreshNames = false;
  List<SubtitleCue>? _previous;
  bool _choosing = false;
  SubtitleOptions? _choices;
  Future<void> Function()? _cancel;
  SecurityController? _security;
  int? _session;
  int _generation = 0;
  bool _loading = false;
  bool _failed = false;
  _SubtitleNotice? _notice;
  bool _foreground = true;
  bool _retired = false;
  bool Function()? _normalMode;
  ModalRoute<dynamic>? _review;
  _PersonalAction? _pending;
  FileIssue? _issue;
  String? _saved;
  bool _known = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controls.addListener(_selectionChanged);
    widget.controls._view.trackChanges.addListener(_tracksChanged);
    _previous = widget.controls.cues;
    _choosing = widget.controls._working;
    _readEmbeddedNames();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  void _tracksChanged() {
    if (!mounted || _retired || widget.embeddedNames == null) return;
    _refreshNames = true;
    // Native tracks can arrive in a burst. Share the decoder channel with
    // cue transfer and keep only one outstanding label refresh.
    if (_readingNames ||
        !_foreground ||
        widget.controls._working ||
        widget.lease?.closing == true ||
        widget.canSelect?.call() == false) {
      return;
    }
    _refreshNames = false;
    _readEmbeddedNames(refresh: true);
  }

  void _readEmbeddedNames({bool refresh = false}) {
    final read = ++_namesRequest;
    final tracks = widget.controls._view.trackChanges.value;
    if (!refresh) _listedTracks = widget.embeddedNames == null ? null : tracks;
    final request = refresh
        ? widget.controls._view.trackNames()
        : widget.embeddedNames;
    _readingNames = request != null;
    if (request == null) return;
    final controls = widget.controls;
    final lease = widget.lease;
    void finish(List<String>? names) {
      if (!mounted || read != _namesRequest) return;
      _readingNames = false;
      if (_retired ||
          widget.canSelect?.call() == false ||
          !identical(controls, widget.controls) ||
          !identical(lease, widget.lease) ||
          lease?.closing == true ||
          _security?.sealed == true ||
          _session != _security?.coverSession) {
        return;
      }
      if (_refreshNames || !_foreground || controls._working) {
        _tracksChanged();
        return;
      }
      if (names != null &&
          (tracks != _listedTracks ||
              !listEquals(_embedded ?? widget.embedded, names))) {
        setState(() {
          _listedTracks = tracks;
          _embedded = names;
        });
      }
    }

    unawaited(request.then<void>(finish, onError: (Object _) => finish(null)));
  }

  void _selectionChanged() {
    final controls = widget.controls;
    final finished = _choosing && !controls._working;
    _choosing = controls._working;
    if (!finished) return;
    if (_refreshNames) _tracksChanged();
    final changed = !identical(_previous, controls.cues);
    _previous = controls.cues;
    if (!changed && controls._problem == null) return;
    final track = controls.timingTrack;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_retired &&
          _foreground &&
          identical(controls, widget.controls) &&
          track == controls.timingTrack &&
          !controls._working &&
          _scroll.hasClients) {
        _scroll.jumpTo(0);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    _normalMode = () => reading?.incognito == false;
    if (security?.sealed == true ||
        widget.offline && reading?.incognito != false) {
      _retired = true;
    }
    if (!identical(_security, security) ||
        _session != security?.coverSession ||
        _retired) {
      _clear();
      _security = security;
      _session = security?.coverSession;
    }
    _discover();
  }

  @override
  void didUpdateWidget(SubtitlePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controls, widget.controls)) {
      oldWidget.controls.removeListener(_selectionChanged);
      oldWidget.controls._view.trackChanges.removeListener(_tracksChanged);
      widget.controls._view.trackChanges.addListener(_tracksChanged);
      widget.controls.addListener(_selectionChanged);
      _choosing = widget.controls._working;
      _previous = widget.controls.cues;
    } else if (!identical(widget.lease, oldWidget.lease) ||
        !listEquals(widget.languages, oldWidget.languages)) {
      // Never reinterpret a failed index in a replacement subtitle list.
      widget.controls._forgetFailure();
    }
    if (!identical(widget.embeddedNames, oldWidget.embeddedNames) ||
        !identical(widget.controls, oldWidget.controls) ||
        !identical(widget.lease, oldWidget.lease)) {
      _refreshNames = false;
      _embedded = null;
      _readEmbeddedNames();
    }
    if (!identical(widget.controls, oldWidget.controls) ||
        !identical(widget.lease, oldWidget.lease) ||
        widget.sourceExpiresAt != oldWidget.sourceExpiresAt ||
        widget.offline != oldWidget.offline ||
        widget.showAlternatives != oldWidget.showAlternatives) {
      _clear();
      _discover();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _foreground) return;
    setState(() {
      _foreground = resumed;
      if (resumed) {
        if (_refreshNames) _tracksChanged();
        _discover();
      } else {
        _clear();
      }
    });
  }

  void _clear() {
    _generation++;
    final cancel = _cancel;
    _cancel = null;
    if (cancel != null) unawaited(cancel());
    _loading = _failed = false;
    _notice = null;
    _choices = null;
    _pending = null;
    _known = false;
    _issue = null;
    _saved = null;
    final review = _review;
    _review = null;
    if (review != null) _dismissReview(review);
  }

  void _dismissReview(ModalRoute<dynamic> review) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (review.isActive) review.navigator?.removeRoute(review);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controls.removeListener(_selectionChanged);
    widget.controls._view.trackChanges.removeListener(_tracksChanged);
    _scroll.dispose();
    _clear();
    super.dispose();
  }

  bool _current(int generation) =>
      mounted &&
      !_retired &&
      _foreground &&
      generation == _generation &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      widget.lease?.closing == false &&
      widget.canSelect?.call() != false;

  bool get _expired => widget.sourceExpiresAt?.isAfter(DateTime.now()) == false;

  void _discover() {
    if (_personalAllowed && !_known && _issue == null && _pending == null) {
      // Fetch an opaque revision only. Reading the file is a separate action.
      unawaited(_personal(_PersonalAction.status, initial: true));
    }
    if (widget.offline ||
        _expired ||
        _loading ||
        _failed ||
        _choices != null ||
        !widget.showAlternatives ||
        !_current(_generation)) {
      return;
    }
    _loading = true;
    unawaited(_readOptions(_generation, widget.lease!.address));
  }

  bool get _personalAllowed =>
      _current(_generation) &&
      widget.offline &&
      _security?.sealed == false &&
      _normalMode?.call() == true;

  Future<void> _editTiming(int track, int display) async {
    final host = ModalRoute.of(context);
    final generation = _generation;
    final controls = widget.controls;
    final lease = widget.lease;
    final before = controls.delay;
    final normal = _normalMode?.call();
    bool current() =>
        mounted &&
        !_retired &&
        _foreground &&
        generation == _generation &&
        widget._exactTiming &&
        _pending == null &&
        _security?.sealed != true &&
        _security?.coverSession == _session &&
        _normalMode?.call() == normal &&
        identical(widget.lease, lease) &&
        lease?.closing != true &&
        identical(controls, widget.controls) &&
        controls.canAdjustTiming &&
        controls.timingTrack == track &&
        controls._displayId == display &&
        controls.delay == before;
    if (_review != null || host?.isCurrent != true || !current()) return;

    final dialog = DialogRoute<int>(
      context: context,
      builder: (_) => _DelayEntry(before),
    );
    void invalidate() {
      if (identical(_review, dialog) && !current()) {
        _review = null;
        _dismissReview(dialog);
      }
    }

    _review = dialog;
    controls.addListener(invalidate);
    int? value;
    try {
      value = await Navigator.of(context, rootNavigator: true).push(dialog);
      if (!identical(_review, dialog)) return;
    } finally {
      controls.removeListener(invalidate);
      if (identical(_review, dialog)) _review = null;
    }
    if (value == null ||
        !current() ||
        host?.isCurrent != true ||
        value == before) {
      return;
    }
    await controls.applyDelay(value);
  }

  Future<void> _personal(_PersonalAction action, {bool initial = false}) async {
    final controls = widget.controls;
    final status = action == _PersonalAction.status;
    if (!_personalAllowed ||
        _pending != null ||
        !status &&
            (!_known || controls._personalBusy || !controls._view.ready)) {
      return;
    }
    final lease = widget.lease!;
    final generation = _generation;
    final revision = _saved;
    final route = status ? null : ModalRoute.of(context);
    final track = controls._loadId;
    final cues = controls.cues;
    final translationRevision = controls.translationRevision;
    final completed = controls._completed;
    final configuration = controls._configuration;
    final delay = controls.delay;
    final target = controls._target;
    final complete = controls._hasTranslation;
    final saving = action == _PersonalAction.save;
    final removing = action == _PersonalAction.delete;
    bool active() =>
        _current(generation) &&
        _personalAllowed &&
        identical(widget.lease, lease) &&
        identical(widget.controls, controls) &&
        !controls._disposed &&
        (status || route?.isCurrent == true);
    bool approved() =>
        active() &&
        _pending == action &&
        _saved == revision &&
        controls._loadId == track &&
        !controls._personalBusy &&
        controls._view.ready &&
        (!saving ||
            controls._canSave(revision) &&
                controls.delay == delay &&
                identical(controls.cues, cues) &&
                controls.translationRevision == translationRevision &&
                controls._configuration == configuration &&
                controls._completed == completed &&
                controls._target == target &&
                controls._hasTranslation == complete);
    if (!active() ||
        saving && !controls._canSave(revision) ||
        !saving && !status && revision == null) {
      return;
    }
    void start() {
      _pending = action;
      _issue = null;
    }

    if (initial) {
      start();
    } else {
      setState(start);
    }
    try {
      if (status) {
        final saved = await mediaDownloads.personalRevision(
          lease,
          allowed: active,
        );
        if (active()) {
          _saved = saved;
          _known = true;
        }
        return;
      }
      final s = context.l10n;
      if (action == _PersonalAction.restore) {
        controls.pauseTranslation();
        final saved = await mediaDownloads.loadPersonal(
          lease,
          revision!,
          allowed: approved,
        );
        if (!approved()) return;
        await controls._load(
          personal: (captions: saved, revision: revision),
          alternativeName: s.personalCaptionsTitle,
          allowed: active,
        );
        return;
      }
      final includeTranslation = await _confirmPersonal(
        context,
        removing: removing,
        replacing: revision != null,
        target: saving && complete ? target : null,
        partial: saving && !complete && completed > 0,
        onRoute: (route) {
          if (generation == _generation && mounted && _personalAllowed) {
            _review = route;
          } else {
            _dismissReview(route);
          }
        },
      );
      if (includeTranslation == null || !mounted || !active()) return;
      final captions = saving
          ? await controls._personalCopy(approved, includeTranslation)
          : null;
      if (!approved() || saving && captions == null) {
        if (mounted && saving && active()) {
          notify(context, s.personalCaptionsSelectionChanged);
        }
        return;
      }
      final saved = await mediaDownloads.savePersonal(
        lease,
        revision: revision,
        captions: captions,
        approved: approved,
      );
      if (!mounted || !active()) return;
      if (saving && saved == null || removing && saved != null) {
        _saved = null;
        _known = false;
        _issue = FileIssue.changed;
        return;
      }
      _saved = saved;
      if (controls._loadId == track &&
          revision != null &&
          controls._restored == revision) {
        if (removing) {
          controls.reset();
        } else {
          controls._restored = saved;
        }
      }
      notify(
        context,
        removing ? s.personalCaptionsRemoved : s.personalCaptionsSaved,
      );
    } catch (error) {
      if (active()) {
        _issue = error is OfflineMediaError ? error.issue : FileIssue.storage;
        if (_issue == FileIssue.changed || _issue == FileIssue.unsupported) {
          _known = false;
          _saved = null;
        }
      }
    } finally {
      if (mounted && _generation == generation) {
        _review = null;
        setState(() => _pending = null);
      }
    }
  }

  Future<void> _readOptions(int generation, String ticket) async {
    try {
      final request = widget.controls._reader.alternatives(ticket);
      _cancel = request.cancel;
      final choices = await request.result;
      if (_current(generation)) setState(() => _choices = choices);
    } catch (_) {
      if (_current(generation)) {
        setState(() {
          _choices = null;
          _failed = true;
        });
      }
    } finally {
      if (_current(generation)) {
        _cancel = null;
        _loading = false;
      }
    }
  }

  Future<void> _choose(
    SubtitleOptions choices, {
    SubtitleOptions? matches,
  }) async {
    final generation = _generation;
    final route = ModalRoute.of(context);
    bool active() =>
        _current(generation) && route?.isCurrent == true && !_expired;
    final controls = widget.controls;
    final track = controls._loadId;
    // Off changes the display without replacing the installed track. An
    // older search must not turn captions back on or start a second request.
    final display = controls._displayId;
    bool unchanged() =>
        active() &&
        controls._loadId == track &&
        controls._displayId == display &&
        !controls._working &&
        !controls._applyingTranslation &&
        (_pending == null || _pending == _PersonalAction.status);
    bool canChoose() => unchanged() && choices == _choices;
    bool acceptTap() {
      // A ticket may expire while this sheet or its confirmation is open.
      if (_current(generation) && _expired) setState(() => _choices = null);
      return canChoose();
    }

    if (!acceptTap()) return;
    final s = context.l10n;
    final ticket = widget.lease!.address;
    final displayed = matches ?? choices;
    // Both sheets and confirmations belong to this ticket. Dismiss only
    // their own route if backgrounding or replacement retires the results.
    void trackReview(ModalRoute<dynamic> review) {
      if (!_current(generation)) {
        _dismissReview(review);
      } else if (review.isCurrent) {
        _review = review;
      }
    }

    final names = sourceCaptionLabels(s, [
      for (final row in displayed.tracks) row.title,
    ]);
    final list = ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      itemCount: displayed.tracks.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(
              s.videoOtherCaptions,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            subtitle: displayed.truncated ? Text(s.attachmentTruncated) : null,
          );
        }
        final item = displayed.tracks[index - 1];
        final detail = [
          ?item.language,
          ?item.extractor,
          if (!item.provider) ...item.origins,
        ].join(' · ');
        return ListTile(
          leading: Icon(
            item.provider ? Icons.search : Icons.subtitles_outlined,
          ),
          title: Text(
            item.provider
                ? s.videoSearchProvider(item.title)
                : names[index - 1],
          ),
          subtitle: detail.isEmpty ? null : Text(detail),
          onTap: () {
            if (_current(generation) &&
                ModalRoute.isCurrentOf(context) == true) {
              Navigator.pop(context, index - 1);
            }
          },
        );
      },
    );
    final slot = await sheet<int>(
      context,
      Builder(
        builder: (owner) {
          trackReview(ModalRoute.of(owner)!);
          return list;
        },
      ),
    );
    if (!mounted || generation != _generation) return;
    _review = null;
    if (slot == null || !acceptTap()) return;
    final choice = displayed.tracks[slot];
    if (_notice != null) setState(() => _notice = null);
    if (choice.provider) {
      final approved = await confirmReaderAction(
        context,
        s.videoSearchProvider(choice.title),
        s.videoSearchConsent(choice.origins.join('\n')),
        action: s.search,
        onRoute: trackReview,
      );
      if (!mounted || generation != _generation) return;
      _review = null;
      if (!approved || !acceptTap()) return;
      setState(() => _loading = true);
      SubtitleOptions? found;
      try {
        final request = controls._reader.discover(
          ticket,
          choice,
          approved: canChoose,
        );
        _cancel = request.cancel;
        found = await request.result;
      } catch (_) {
        if (mounted && canChoose()) {
          setState(() => _notice = _SubtitleNotice.unavailable);
        }
      } finally {
        if (mounted && _generation == generation) {
          _cancel = null;
          setState(() => _loading = false);
        }
      }
      if (!mounted || !canChoose() || found == null) return;
      // Refresh the combined list from the ticket, including earlier searches.
      setState(() => _loading = true);
      await _readOptions(generation, ticket);
      if (!mounted || !unchanged()) return;
      final combined = _choices;
      if (combined == null) return;
      if (!combined.tracks.any(
        (item) =>
            item.provider &&
            item.id == choice.id &&
            listEquals(item.origins, choice.origins),
      )) {
        setState(() => _notice = _SubtitleNotice.unavailable);
        return;
      }
      if (found.tracks.isEmpty) {
        setState(() => _notice = _SubtitleNotice.empty);
        return;
      }
      final preferred = controls.preferredTrack(context, [
        for (final row in found.tracks) row.language ?? row.title,
      ]);
      final match = preferred == null ? null : found.tracks[preferred];
      if (match == null ||
          match.provider ||
          controls.cues.isNotEmpty ||
          !match.origins.every(choice.origins.contains)) {
        // The bounded catalog can omit even a freshly selected track. Use
        // this service's approved result for the picker, keeping the combined
        // catalog available when the viewer returns to Other captions. A new
        // destination also needs a visible choice before contacting it.
        await _choose(combined, matches: found);
        return;
      }
      await _loadOption(ticket, match, generation, active);
      return;
    }
    await _loadOption(ticket, choice, generation, active, label: names[slot]);
  }

  Future<void> _loadOption(
    String ticket,
    SubtitleOption choice,
    int generation,
    bool Function() active, {
    String? label,
  }) async {
    await widget.controls._load(
      lease: widget.lease,
      index: -1,
      alternativeName: label ?? choice.title,
      allowed: active,
      alternative: () async {
        if (!active()) return null;
        final request = widget.controls._reader.loadAlternative(
          ticket,
          choice,
          approved: active,
        );
        _cancel = request.cancel;
        try {
          final cues = await request.result;
          return active() ? cues : null;
        } catch (_) {
          if (!active()) return null;
          rethrow;
        } finally {
          if (generation == _generation) _cancel = null;
        }
      },
    );
  }

  Widget? _options(BuildContext context) {
    final s = context.l10n;
    if (_expired && !widget.offline && widget.showAlternatives) {
      if (widget.controls._failedSourceTrack != null) return null;
      return ListTile(title: Text(s.videoExpired));
    }
    if (_loading) return const LinearProgressIndicator();
    if (_failed) {
      return ListTile(
        leading: const Icon(Icons.subtitles_off_outlined),
        title: Text(s.videoLoadTrackFailure),
        trailing: TextButton(
          onPressed: () => setState(() {
            _failed = false;
            _discover();
          }),
          child: Text(s.retry),
        ),
      );
    }
    final choices = _choices;
    final message = switch (_notice) {
      _SubtitleNotice.empty => s.noResultsFound,
      _SubtitleNotice.unavailable => s.videoLoadTrackFailure,
      null => null,
    };
    final notice = message == null
        ? null
        : Semantics(liveRegion: true, child: Text(message));
    if (choices == null || choices.tracks.isEmpty) return notice;
    return ListTile(
      leading: const Icon(Icons.playlist_add_rounded),
      title: Text(s.videoOtherCaptions),
      subtitle: notice,
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap:
          widget.controls._working ||
              widget.controls._applyingTranslation ||
              _pending != null && _pending != _PersonalAction.status
          ? null
          : () => _choose(choices),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_retired ||
        widget.lease?.closing == true ||
        widget.canSelect?.call() == false) {
      return Padding(
        padding: Space.sheet,
        child: Text(context.l10n.videoLocked),
      );
    }
    final host = ModalRoute.of(context);
    final panel = widget;
    final generation = _generation;
    final security = _security;
    final session = _session;
    final normal = _normalMode?.call();
    // The system picker may briefly background the app. Bind its reply to
    // the same open sheet and security session, not a lifecycle generation.
    bool selecting() =>
        mounted &&
        !_retired &&
        host?.isCurrent != false &&
        identical(panel.controls, widget.controls) &&
        identical(panel.lease, widget.lease) &&
        panel.lease?.closing != true &&
        identical(security, _security) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        normal == _normalMode?.call() &&
        panel.canSelect?.call() != false;
    return ListenableBuilder(
      listenable: widget.controls,
      builder: (context, _) => widget._build(
        context,
        _options(context),
        _personalAllowed
            ? _PersonalSection(
                controls: widget.controls,
                revision: _saved,
                pending: _pending,
                known: _known,
                issue: _issue,
                onAction: _personal,
              )
            : null,
        _pending != null && _pending != _PersonalAction.status,
        _listedTracks == null ||
                _listedTracks == widget.controls._view.trackChanges.value
            ? _embedded ?? widget.embedded
            : const [],
        _scroll,
        selecting,
        generation,
        () =>
            _current(generation) &&
            listEquals(panel.languages, widget.languages),
        _foreground && widget._exactTiming && _pending == null
            ? _editTiming
            : null,
      ),
    );
  }
}

// Keep direction separate so a numeric keypad without a minus key can
// enter both directions. The decoder sees only the confirmed result.
class _DelayEntry extends StatefulWidget {
  const _DelayEntry(this.delay);
  final int delay;

  @override
  State<_DelayEntry> createState() => _DelayEntryState();
}

class _DelayEntryState extends State<_DelayEntry> {
  late bool _earlier = widget.delay < 0;
  late final _amount = widget.delay.abs().toString();
  late final _input = TextEditingController(text: _amount)
    ..selection = TextSelection(baseOffset: 0, extentOffset: _amount.length);
  bool _invalid = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    if (ModalRoute.isCurrentOf(context) != true) return;
    final ms = positiveInteger(_input.text, allowZero: true);
    if (ms == null || ms > SubtitleControls.maxDelay) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(context, _earlier ? -ms : ms);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final range = s.tuningRange(
      s.formatNumber(0),
      s.formatNumber(SubtitleControls.maxDelay),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(s.videoSubtitleDelay),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _input,
            autofocus: true,
            keyboardType: TextInputType.number,
            textDirection: TextDirection.ltr,
            textInputAction: TextInputAction.done,
            onEditingComplete: _submit,
            onChanged: (_) {
              if (_invalid) setState(() => _invalid = false);
            },
            decoration: InputDecoration(
              labelText: s.listeningDelayMilliseconds,
              helperText: range,
              errorText: _invalid ? range : null,
              helperMaxLines: 3,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final earlier in [true, false])
                ChoiceChip(
                  label: Text(
                    earlier ? s.videoCaptionsEarlier : s.videoCaptionsLater,
                  ),
                  selected: earlier == _earlier,
                  onSelected: (_) => setState(() => _earlier = earlier),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.apply)),
      ],
    );
  }
}
