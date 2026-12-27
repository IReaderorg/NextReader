part of 'voice_picker.dart';

const voiceAuditionLimit = 500;

extension _PickerAudition on _VoicePickerState {
  VoiceAudition? get _auditionPort {
    final repository = widget.repository;
    return repository is VoiceAudition &&
            widget.sample != null &&
            widget.active != null &&
            widget.invalidated != null
        ? repository
        : null;
  }

  Future<void> _audition(VoiceAudition port, DeviceVoice voice) async {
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
    final sample = widget.sample!;
    final invalidated = widget.invalidated!;
    final text = sample.text;
    final labels = context.l10n;
    if (text.trim().isEmpty || text.length > voiceAuditionLimit) {
      notify(context, labels.listeningAuditionLength);
      return;
    }

    final revision = _revision;
    final interaction = _interaction;
    final engine = catalog.engine;
    final name = catalog.engines[engine] ?? engine;
    final request = newSpeechToken();
    late final DialogRoute<void> dialog;
    var started = false;
    var finished = false;
    var dismissed = false;
    Future<void>? stopping;

    bool current() =>
        !dismissed &&
        mounted &&
        _validSession &&
        interaction == _interaction &&
        revision == _revision &&
        identical(catalog, _catalog) &&
        engine == _engine &&
        identical(port, widget.repository) &&
        widget.active?.call() == true &&
        sample.text == text &&
        dialog.isCurrent &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    // Both Back and a change behind the dialog revoke just this request.
    // Never use the narration service's global Stop for a device audition.
    void dismiss() {
      if (dismissed) return;
      dismissed = true;
      if (started && !finished) {
        stopping = Future<void>.sync(() => port.cancelVoicePreview(request))
            .catchError((Object _) {
              if (mounted &&
                  interaction == _interaction &&
                  revision == _revision &&
                  _validSession &&
                  widget.active?.call() == true) {
                notify(context, labels.speechUnavailable);
              }
            });
      }
      scheduleMicrotask(() {
        if (dialog.isCurrent) {
          dialog.navigator?.pop();
        } else if (dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
      });
    }

    void sampleChanged() {
      if (sample.text != text) dismiss();
    }

    Future<void> play() async {
      if (started) return;
      if (!current()) {
        dismiss();
        return;
      }
      started = true;
      try {
        await port.previewVoice(
          requestId: request,
          engine: engine,
          voice: voice,
          text: text,
        );
      } catch (_) {
        if (mounted && current()) notify(context, labels.speechUnavailable);
      } finally {
        finished = true;
        dismiss();
      }
    }

    dialog = DialogRoute<void>(
      context: context,
      builder: (context) {
        if (ModalRoute.isCurrentOf(context) != true || !current()) {
          dismiss();
          return const SizedBox.shrink();
        }
        return PopScope<void>(
          onPopInvokedWithResult: (popped, _) {
            if (popped) dismiss();
          },
          child: StatefulBuilder(
            builder: (context, update) => AlertDialog(
              scrollable: true,
              title: Text(labels.listeningPreviewNamedVoice(voice.label)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name.trim().isEmpty ? labels.systemDefault : name),
                  Text(
                    voice.online
                        ? labels.voiceOnline(voice.language)
                        : labels.voiceOffline(voice.language),
                  ),
                  const SizedBox(height: Space.md),
                  Text(text),
                  if (voice.online) ...[
                    const SizedBox(height: Space.md),
                    Text(labels.listeningAuditionConsent),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: dismiss,
                  child: Text(started ? labels.stop : labels.cancel),
                ),
                if (!started)
                  FilledButton.icon(
                    onPressed: () {
                      unawaited(play());
                      update(() {});
                    },
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(labels.play),
                  ),
              ],
            ),
          ),
        );
      },
    );
    _setAudition(dismiss);
    sample.addListener(sampleChanged);
    invalidated.addListener(dismiss);
    try {
      final closed = Navigator.of(context, rootNavigator: true).push(dialog);
      // Start offline voices in the original tap to retain browser activation.
      if (!voice.online) unawaited(play());
      await closed;
    } finally {
      dismiss();
      invalidated.removeListener(dismiss);
      sample.removeListener(sampleChanged);
      await stopping;
      if (identical(_cancelAudition, dismiss)) _setAudition(null);
    }
  }
}
