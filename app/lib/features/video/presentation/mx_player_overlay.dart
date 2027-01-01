import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform, kIsWeb, listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart' show sheet;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../../platform/native_video_init_stub.dart'
    if (dart.library.io) '../../../platform/native_video_init_io.dart';
import '../domain/subtitles.dart' show PlaybackMarker;
import '../domain/video_quality_profile.dart'
    show VideoDecoderMode, VideoPlayerBackend, videoAudioBoostSteps;
import 'video_orientation.dart';
import 'video_surface.dart';

/// True when the platform view composites cleanly beneath a Flutter [Stack].
/// Windows WebView2 uses a native child HWND that paints above overlapping
/// Flutter layers, so Windows docks the Flutter MX bars around the video.
bool get supportsFloatingVideoOverlay =>
    kIsWeb ||
    nativeVideoAvailable ||
    defaultTargetPlatform != TargetPlatform.windows;

enum _VideoFit { contain, cover, fill }

enum _GestureAxis { horizontal, brightness, volume }

/// Modern MX Player–style native Flutter cinema shell.
///
/// Renders floating translucent overlays and full touch gestures (left vertical
/// brightness, right vertical volume, horizontal seek, double-tap ±10s, screen
/// lock, aspect-fit cycling, buffered scrubber, and Flutter speed/quality/audio
/// sheets) on Android, iOS, macOS and Web, and a matching docked Flutter cinema
/// deck on Windows so native WebView2 HWNDs never occlude controls.
class MxVideoPlayerShell extends StatefulWidget {
  const MxVideoPlayerShell({
    super.key,
    required this.surface,
    required this.controls,
    required this.title,
    this.subtitle = '',
    this.markers = const [],
    this.nextEpisodeLabel,
    this.hasCaptions = false,
    this.hasOptions = false,
    this.busy = false,
    this.theater = false,
    this.local = false,
    this.audioOnly = false,
    this.onBack,
    this.onSources,
    this.sourceCount = 0,
    this.sourcesLoading = false,
    this.onSubtitles,
    this.onOptions,
    this.onOfflineLibrary,
    this.onToggleTheater,
    this.onNextEpisode,
    this.hardwareDecoding = true,
    this.onHardwareDecodingChanged,
    this.playerBackend = VideoPlayerBackend.native,
    this.onPlayerBackendChanged,
    this.audioBoost = 100,
    this.onAudioBoostChanged,
    this.inPipMode = false,
    this.onEnterPip,
    this.onRememberIntro,
    this.autoSkipIntro = false,
    this.onAutoSkipIntroChanged,
  });

  final Widget surface;
  final VideoControls controls;
  final String title;
  final String subtitle;
  final List<PlaybackMarker> markers;
  final String? nextEpisodeLabel;
  final bool hasCaptions;
  final bool hasOptions;
  final bool busy;
  final bool theater;
  final bool local;
  final bool audioOnly;
  final VoidCallback? onBack;
  final VoidCallback? onSources;
  final int sourceCount;
  final bool sourcesLoading;
  final VoidCallback? onSubtitles;
  final VoidCallback? onOptions;
  final VoidCallback? onOfflineLibrary;
  final VoidCallback? onToggleTheater;
  final VoidCallback? onNextEpisode;
  final bool hardwareDecoding;
  final ValueChanged<bool>? onHardwareDecodingChanged;
  final VideoPlayerBackend playerBackend;
  final ValueChanged<VideoPlayerBackend>? onPlayerBackendChanged;
  final int audioBoost;
  final ValueChanged<int>? onAudioBoostChanged;
  final bool inPipMode;
  final VoidCallback? onEnterPip;
  final VoidCallback? onRememberIntro;
  final bool autoSkipIntro;
  final ValueChanged<bool>? onAutoSkipIntroChanged;

  @override
  State<MxVideoPlayerShell> createState() => _MxVideoPlayerShellState();
}

class _MxVideoPlayerShellState extends State<MxVideoPlayerShell>
    with WidgetsBindingObserver {
  static const _rates = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  final _surfaceKey = GlobalKey();
  final _deckKey = GlobalKey();
  final _skipKey = GlobalKey();

  bool _hudVisible = true;
  bool _locked = false;
  bool _showUnlock = false;
  bool _showRemaining = false;
  double _brightness = 1.0;
  _VideoFit _fit = _VideoFit.contain;

  // Interactive scrubbing state.
  double? _scrubMs;
  bool Function()? _scrubSession, _panSession;

  // Touch gesture state (floating overlay mode).
  _GestureAxis? _gestureAxis;
  Offset? _dragStart;
  int _dragStartPosMs = 0;
  int? _dragTargetPosMs;
  double _dragStartVol = 1.0;
  double _dragStartBright = 1.0;
  double? _meterFraction;
  bool _meterBrightness = false;

  // Double-tap seek feedback.
  int _doubleTapSide = 0; // -1 left, +1 right
  int _doubleTapAccumSec = 0;

  // Long-press temporary 2x playback speed boost.
  double? _boostSavedSpeed;

  // Automatic 5-second countdown to Next Episode when playback ends.
  int? _nextCountdownSec;
  bool _nextCountdownCancelled = false;
  Timer? _nextCountdownTimer;

  // Brief center toast (e.g. aspect fit or lock state).
  String? _toastText;

  Timer? _hudTimer;
  Timer? _unlockTimer;
  Timer? _toastTimer;
  Timer? _meterTimer;
  Timer? _doubleTapTimer;

  ValueListenable<VideoHudState> get _hud => widget.controls.hudState;

  final _orientation = VideoOrientation();
  ReadingPreferences? _preferences;
  bool? _sessionLandscape;
  bool _onStage = false;
  bool _canRotate = false;

  bool get _video =>
      widget.local ? _hud.value.hasLocalVideo : !widget.audioOnly;
  bool get _landscape =>
      _sessionLandscape ?? _preferences?.videoLandscape ?? true;

  void _syncOrientation({bool resumed = false}) {
    _orientation.request(
      _onStage && _canRotate && _video ? _landscape : null,
      resumed: resumed,
    );
  }

  Future<void> _rotate() async {
    final prefs = _preferences;
    if (!_onStage || !_canRotate || !_video || widget.busy) return;
    _wakeHud();
    if (prefs == null || prefs.incognito) {
      setState(() => _sessionLandscape = !_landscape);
      _syncOrientation();
      return;
    }
    if (prefs.savingVideoLandscape) return;
    try {
      await prefs.saveVideoLandscape(!_landscape);
    } catch (_) {
      if (mounted && _onStage && _video && prefs == _preferences) {
        _showToast(context.l10n.videoRotationSaveFailed);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _hud.addListener(_onHudState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _preferences = ReadingScope.maybeOf(context);
    if (_preferences?.incognito == false) _sessionLandscape = null;
    _onStage = TickerMode.valuesOf(context).enabled;
    _canRotate = VideoOrientation.supported(context);
    _syncOrientation();
  }

  @override
  void didChangeMetrics() {
    _cancelGestures();
    final supported = VideoOrientation.supported(context);
    if (supported == _canRotate) return;
    setState(() => _canRotate = supported);
    _syncOrientation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncOrientation(resumed: true);
    } else if (!videoPageFocused) {
      _cancelGestures();
    }
  }

  @override
  void didUpdateWidget(MxVideoPlayerShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controls, widget.controls)) {
      _sessionLandscape = null;
      oldWidget.controls.hudState.removeListener(_onHudState);
      _hud.addListener(_onHudState);
    }
    if (widget.busy || !identical(oldWidget.controls, widget.controls)) {
      _cancelGestures();
    }
    if (oldWidget.hasCaptions && !widget.hasCaptions) {
      widget.controls.setCaptionInset(0);
    }
    _syncOrientation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _orientation.request(null);
    _hud.removeListener(_onHudState);
    _hudTimer?.cancel();
    _unlockTimer?.cancel();
    _toastTimer?.cancel();
    _meterTimer?.cancel();
    _doubleTapTimer?.cancel();
    _nextCountdownTimer?.cancel();
    super.dispose();
  }

  bool _shouldAutoAdvance(VideoHudState s) =>
      widget.nextEpisodeLabel != null &&
      widget.onNextEpisode != null &&
      (s.ended ||
          (widget.autoSkipIntro &&
              s.playing &&
              s.skipKind == 'outro' &&
              s.skipEndMs > s.positionMs));

  void _startNextCountdown() {
    if (_nextCountdownCancelled ||
        _nextCountdownTimer != null ||
        widget.nextEpisodeLabel == null ||
        widget.onNextEpisode == null) {
      return;
    }
    setState(() => _nextCountdownSec = 5);
    _nextCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted ||
          !_shouldAutoAdvance(_hud.value) ||
          _nextCountdownCancelled) {
        _cancelNextCountdown();
        return;
      }
      final left = (_nextCountdownSec ?? 1) - 1;
      if (left <= 0) {
        timer.cancel();
        _nextCountdownTimer = null;
        setState(() => _nextCountdownSec = null);
        widget.onNextEpisode?.call();
      } else {
        setState(() => _nextCountdownSec = left);
      }
    });
  }

  void _cancelNextCountdown({bool userCancelled = false}) {
    _nextCountdownTimer?.cancel();
    _nextCountdownTimer = null;
    if (userCancelled) _nextCountdownCancelled = true;
    if (_nextCountdownSec != null && mounted) {
      setState(() => _nextCountdownSec = null);
    } else {
      _nextCountdownSec = null;
    }
  }

  void _onHudState() {
    final s = _hud.value;
    if (widget.local) _syncOrientation();
    if (_shouldAutoAdvance(s)) {
      _startNextCountdown();
    } else {
      _nextCountdownCancelled = false;
      if (_nextCountdownTimer != null) _cancelNextCountdown();
    }
    final stopped = !s.playing || s.ended || s.hasError;
    if (stopped || s.buffering) {
      _hudTimer?.cancel();
      _hudTimer = null;
      if (stopped && !_locked && !_hudVisible && mounted) {
        setState(() => _hudVisible = true);
      }
    } else if (_hudVisible && _hudTimer == null) {
      _scheduleHide();
    }
  }

  bool _isLoading(VideoHudState hud) =>
      !hud.hasError &&
      (hud.buffering || widget.busy || (!widget.local && !hud.hasMedia));

  void _scheduleHide() {
    _hudTimer?.cancel();
    _hudTimer = null;
    if (!supportsFloatingVideoOverlay) return;
    final s = _hud.value;
    if (_locked ||
        !s.playing ||
        s.ended ||
        _scrubMs != null ||
        s.hasError ||
        s.buffering) {
      return;
    }
    _hudTimer = Timer(const Duration(milliseconds: 3500), () {
      _hudTimer = null;
      if (!mounted || _locked || !_hud.value.playing || _scrubMs != null) {
        return;
      }
      setState(() => _hudVisible = false);
    });
  }

  void _wakeHud() {
    if (_locked) {
      _flashUnlock();
      return;
    }
    if (!_hudVisible) setState(() => _hudVisible = true);
    _scheduleHide();
  }

  void _toggleHud() {
    if (_locked) {
      _flashUnlock();
      return;
    }
    if (_hudVisible && _hud.value.playing && !_hud.value.ended) {
      _hudTimer?.cancel();
      _hudTimer = null;
      setState(() => _hudVisible = false);
    } else {
      _wakeHud();
    }
  }

  void _flashUnlock() {
    _unlockTimer?.cancel();
    setState(() => _showUnlock = true);
    _unlockTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted && _locked) setState(() => _showUnlock = false);
    });
  }

  void _setLocked(bool value) {
    final s = context.l10n;
    _hudTimer?.cancel();
    _unlockTimer?.cancel();
    setState(() {
      _locked = value;
      _hudVisible = !value;
      _showUnlock = value;
    });
    _showToast(value ? s.chapterFilterLocked : s.unlockApp);
    if (value) {
      _flashUnlock();
    } else {
      _scheduleHide();
    }
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  void _showMeter({required bool brightness, required double fraction}) {
    _meterTimer?.cancel();
    setState(() {
      _meterBrightness = brightness;
      _meterFraction = fraction.clamp(0.0, 1.0);
    });
    _meterTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _meterFraction = null);
    });
  }

  String _fitLabel(AppStrings s, _VideoFit fit) => switch (fit) {
    _VideoFit.contain => s.readingFlowFitPage,
    _VideoFit.cover => s.readingFlowFitWidth,
    _VideoFit.fill => s.readingFlowFitHeight,
  };

  IconData _fitIcon(_VideoFit fit) => switch (fit) {
    _VideoFit.contain => Icons.fit_screen_rounded,
    _VideoFit.cover => Icons.crop_free_rounded,
    _VideoFit.fill => Icons.aspect_ratio_rounded,
  };

  void _cycleFit() {
    final next = _VideoFit.values[(_fit.index + 1) % _VideoFit.values.length];
    setState(() => _fit = next);
    unawaited(widget.controls.setFit(next.name));
    _showToast(_fitLabel(context.l10n, next));
    _wakeHud();
  }

  void _triggerDoubleTapSeek(int side) {
    final hud = _hud.value;
    if (_locked || !hud.seekable || hud.live || widget.busy) return;
    _doubleTapTimer?.cancel();
    final same = _doubleTapSide == side;
    final nextSec = same ? _doubleTapAccumSec + 10 : 10;
    setState(() {
      _doubleTapSide = side;
      _doubleTapAccumSec = nextSec;
    });
    unawaited(widget.controls.seekBy(side * 10000));
    _doubleTapTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() {
          _doubleTapSide = 0;
          _doubleTapAccumSec = 0;
        });
      }
    });
  }

  bool Function() _captureInteraction() {
    final controls = widget.controls;
    final current = controls.captureTrackSession();
    return () =>
        mounted &&
        identical(controls, widget.controls) &&
        current() &&
        !widget.busy &&
        _onStage &&
        !_locked &&
        videoPageFocused &&
        ModalRoute.isCurrentOf(context) != false;
  }

  bool _canSeek(bool Function()? current) =>
      current?.call() == true &&
      _hud.value.seekable &&
      !_hud.value.live &&
      !_hud.value.hasError;

  void _startSpeedBoost() {
    if (_locked ||
        widget.busy ||
        _boostSavedSpeed != null ||
        !_hud.value.hasMedia ||
        !_hud.value.supportsSpeed ||
        !_hud.value.playing) {
      return;
    }
    setState(() => _boostSavedSpeed = _hud.value.speed);
    unawaited(widget.controls.setSpeed(2.0));
  }

  void _endSpeedBoost() {
    final saved = _boostSavedSpeed;
    if (saved == null) return;
    if (mounted) {
      setState(() => _boostSavedSpeed = null);
    } else {
      _boostSavedSpeed = null;
    }
    unawaited(widget.controls.setSpeed(saved));
  }

  void _cancelGestures() {
    _endSpeedBoost();
    if (_scrubSession == null && _panSession == null) return;
    setState(() {
      _scrubSession = _panSession = null;
      _scrubMs = null;
      _dragTargetPosMs = null;
      _dragStart = null;
      _gestureAxis = null;
    });
    _scheduleHide();
  }

  void _finishScrub() {
    // The last movement and pointer-up can both precede the next paint.
    final target = _scrubMs;
    final current = _scrubSession;
    _cancelGestures();
    if (target != null && _canSeek(current)) {
      unawaited(widget.controls.seekTo(target.round()));
    }
  }

  void _onPanStart(DragStartDetails details, Size size) {
    if (_locked || widget.busy) return;
    final hud = _hud.value;
    _panSession = _captureInteraction();
    _dragStart = details.localPosition;
    _gestureAxis = null;
    _dragStartPosMs = hud.positionMs;
    _dragTargetPosMs = null;
    _dragStartVol = hud.muted ? 0.0 : hud.volume;
    _dragStartBright = _brightness;
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    if (_locked || _dragStart == null || widget.busy) return;
    final delta = details.localPosition - _dragStart!;
    if (_gestureAxis == null) {
      if (delta.distance < 12) return;
      if (delta.dx.abs() >= delta.dy.abs()) {
        if (!_hud.value.seekable || _hud.value.live) return;
        _gestureAxis = _GestureAxis.horizontal;
      } else {
        final leftHalf = _dragStart!.dx < size.width * 0.5;
        _gestureAxis = leftHalf ? _GestureAxis.brightness : _GestureAxis.volume;
      }
    }
    switch (_gestureAxis!) {
      case _GestureAxis.horizontal:
        final dur = _hud.value.durationMs;
        if (dur <= 0) return;
        final spanMs = dur.clamp(0, 90000);
        final offsetMs = ((delta.dx / size.width.clamp(160, 2000)) * spanMs)
            .round();
        final target = (_dragStartPosMs + offsetMs).clamp(0, dur);
        setState(() => _dragTargetPosMs = target);
      case _GestureAxis.brightness:
        final frac = -delta.dy / (size.height * 0.65).clamp(140, 800);
        final next = (_dragStartBright + frac * 0.75).clamp(0.25, 1.0);
        _brightness = next;
        unawaited(widget.controls.setBrightness(next));
        _showMeter(brightness: true, fraction: (next - 0.25) / 0.75);
      case _GestureAxis.volume:
        final frac = -delta.dy / (size.height * 0.65).clamp(140, 800);
        final next = (_dragStartVol + frac).clamp(0.0, 1.0);
        unawaited(widget.controls.setVolume(next));
        _showMeter(brightness: false, fraction: next);
    }
  }

  void _onPanEnd(DragEndDetails _) {
    final target = _dragTargetPosMs;
    final current = _panSession;
    _cancelGestures();
    if (target != null && _canSeek(current)) {
      unawaited(widget.controls.seekTo(target));
    }
  }

  Future<void> _openSpeedSheet() async {
    _hudTimer?.cancel();
    final current = _captureInteraction();
    final s = context.l10n;
    final chosen = await sheet<double>(
      context,
      _MxSpeedSheet(
        initial: _hud.value.speed,
        rates: _rates,
        title: s.speed,
        audioBoost: widget.audioBoost,
        onAudioBoostChanged: widget.onAudioBoostChanged,
        hardwareDecoding: widget.hardwareDecoding,
        onHardwareDecodingChanged: widget.onHardwareDecodingChanged,
        playerBackend: widget.playerBackend,
        onPlayerBackendChanged: widget.onPlayerBackendChanged,
        onRememberIntro: widget.onRememberIntro,
        autoSkipIntro: widget.autoSkipIntro,
        onAutoSkipIntroChanged: widget.onAutoSkipIntroChanged,
      ),
    );
    if (chosen != null && mounted) await WidgetsBinding.instance.endOfFrame;
    if (mounted) _scheduleHide();
    if (chosen != null && current() && _hud.value.supportsSpeed) {
      unawaited(widget.controls.setSpeed(chosen));
    }
  }

  Future<void> _openTrackSheet({required bool audio}) async {
    _hudTimer?.cancel();
    final controls = widget.controls;
    final current = _captureInteraction();
    final hud = _hud.value;
    final items = audio ? hud.audioTracks : hud.qualities;
    final s = context.l10n;
    final chosen = await sheet<String>(
      context,
      _MxTrackPickerSheet(
        title: audio ? s.videoAudioTrack : s.videoQuality,
        items: items,
        selected: audio ? hud.selectedAudio : hud.selectedQuality,
      ),
    );
    // Let VideoSurface restore input after the sheet route pops. The decoder
    // deliberately ignores track changes while it is covered.
    if (chosen != null && mounted) await WidgetsBinding.instance.endOfFrame;
    if (mounted) _scheduleHide();
    if (!mounted || chosen == null || !current()) return;
    final latest = audio ? _hud.value.audioTracks : _hud.value.qualities;
    if (!listEquals(items, latest) ||
        latest.where((track) => track.id == chosen).length != 1) {
      _showToast(context.l10n.videoUnavailable);
      return;
    }
    if (audio) {
      await controls.selectAdaptiveAudio(chosen);
    } else {
      await controls.selectAdaptiveQuality(chosen);
    }
  }

  String _formatClock(int ms) {
    final total = (ms / 1000).floor().clamp(0, 359999);
    final h = total ~/ 3600;
    final m = (total ~/ 60) % 60;
    final sec = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = sec.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  String _formatSpeed(double rate) {
    final clean = rate == rate.roundToDouble()
        ? rate.toStringAsFixed(1)
        : rate.toString();
    return '$clean×';
  }

  @override
  Widget build(BuildContext context) {
    final surface = KeyedSubtree(key: _surfaceKey, child: widget.surface);
    if (widget.inPipMode) {
      return ColoredBox(color: Colors.black, child: surface);
    }
    return ValueListenableBuilder<VideoHudState>(
      valueListenable: _hud,
      builder: (context, hud, _) {
        // On local player with no chosen file yet, let the local picker breathe.
        if (widget.local && !hud.hasMedia && hud.localCount == 0) {
          return Column(
            children: [
              if (!widget.theater) _buildTopBar(context, hud, docked: true),
              Expanded(child: surface),
            ],
          );
        }
        if (!supportsFloatingVideoOverlay) {
          return _buildDockedWindowsLayout(context, hud, surface);
        }
        return _buildFloatingOverlayLayout(context, hud, surface);
      },
    );
  }

  /// Windows-safe MX Player layout: Flutter MX top bar, pure chromeless video
  /// stage, and Flutter MX bottom control deck without overlapping the HWND.
  Widget _buildDockedWindowsLayout(
    BuildContext context,
    VideoHudState hud,
    Widget surface,
  ) {
    final s = context.l10n;
    return ColoredBox(
      color: Colors.black,
      child: Column(
        children: [
          if (!widget.theater && !_locked)
            _buildTopBar(context, hud, docked: true),
          Expanded(
            child: Stack(fit: StackFit.expand, children: [surface]),
          ),
          if (_locked)
            Container(
              color: const Color(0xFF0A0C10),
              padding: const EdgeInsets.symmetric(
                horizontal: Space.md,
                vertical: Space.xs,
              ),
              child: Row(
                children: [
                  _MxGlassPill(
                    icon: Icons.lock_rounded,
                    label: s.unlockApp,
                    highlighted: true,
                    onTap: () => _setLocked(false),
                  ),
                ],
              ),
            )
          else
            _buildBottomDeck(context, hud, docked: true),
        ],
      ),
    );
  }

  /// Full-bleed modern MX Player overlay for Android, iOS, macOS, and Web.
  Widget _buildFloatingOverlayLayout(
    BuildContext context,
    VideoHudState hud,
    Widget surface,
  ) {
    final s = context.l10n;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final fadeDuration = reduced
        ? Duration.zero
        : const Duration(milliseconds: 200);
    final showHud = !_locked && _hudVisible;
    final awaitingLocalPick = widget.local && !hud.hasMedia && !hud.hasError;
    final loading = _isLoading(hud);

    return ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final padding = MediaQuery.paddingOf(context);
          final available = size.height - padding.vertical;
          // In a short viewport the central transport would cover the lifted
          // cues. Use the existing scrollable transport row in that case.
          final playlist = widget.local && hud.localCount > 1;
          final inlineTransport =
              widget.hasCaptions &&
              (available < 520 || (playlist && size.width < 350));
          final skipBottom = (showHud ? 124.0 : Space.lg) + padding.bottom;
          if (widget.hasCaptions && size.height > 0) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !widget.hasCaptions) return;
              final deck = showHud
                  ? _deckKey.currentContext?.size?.height
                  : null;
              final skip = _skipKey.currentContext?.size?.height;
              final covered = math.max(
                deck ?? 0.0,
                skip == null ? 0.0 : skipBottom + skip,
              );
              widget.controls.setCaptionInset(covered / size.height);
            });
          }
          return MouseRegion(
            onHover: (_) => _wakeHud(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Chromeless video canvas.
                surface,

                // 2. Full-stage gesture detector (tap, double-tap ±10s, swipes).
                if (!awaitingLocalPick)
                  Positioned.fill(
                    child: Listener(
                      onPointerCancel: (_) => _cancelGestures(),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _toggleHud,
                        onDoubleTapDown: (details) {
                          final third = size.width / 3;
                          if (details.localPosition.dx < third) {
                            _triggerDoubleTapSeek(-1);
                          } else if (details.localPosition.dx > third * 2) {
                            _triggerDoubleTapSeek(1);
                          } else if (!_locked && !widget.busy) {
                            unawaited(widget.controls.togglePlayback());
                            _wakeHud();
                          }
                        },
                        onDoubleTap: () {},
                        onLongPressStart: (_) => _startSpeedBoost(),
                        onLongPressEnd: (_) => _endSpeedBoost(),
                        onLongPressCancel: _endSpeedBoost,
                        onPanStart: (d) => _onPanStart(d, size),
                        onPanUpdate: (d) => _onPanUpdate(d, size),
                        onPanEnd: _onPanEnd,
                        onPanCancel: _cancelGestures,
                      ),
                    ),
                  ),

                // 3. Double-tap curved seek ripple feedback.
                if (_boostSavedSpeed != null)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + Space.md,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .72),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: Space.md,
                              vertical: Space.xs,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '2×',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                                SizedBox(width: 4),
                                Icon(
                                  Icons.fast_forward_rounded,
                                  color: Colors.white,
                                  size: 16,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_doubleTapSide != 0)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: _doubleTapSide < 0 ? 0 : null,
                    right: _doubleTapSide > 0 ? 0 : null,
                    width: size.width * 0.36,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .14),
                          borderRadius: BorderRadius.horizontal(
                            right: _doubleTapSide < 0
                                ? const Radius.circular(180)
                                : Radius.zero,
                            left: _doubleTapSide > 0
                                ? const Radius.circular(180)
                                : Radius.zero,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _doubleTapSide < 0
                                  ? Icons.fast_rewind_rounded
                                  : Icons.fast_forward_rounded,
                              color: Colors.white,
                              size: 34,
                            ),
                            const SizedBox(height: Space.xs),
                            Text(
                              '${_doubleTapSide < 0 ? '−' : '+'}${_formatClock(_doubleTapAccumSec * 1000)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 4. Floating Top Gradient Bar.
                if (!widget.theater)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: !showHud,
                      child: AnimatedOpacity(
                        opacity: showHud ? 1 : 0,
                        duration: fadeDuration,
                        child: _buildTopBar(context, hud, docked: false),
                      ),
                    ),
                  ),

                // 5. Center MX Transport Controls (Rewind / Play-Pause / Forward).
                if (!awaitingLocalPick && !inlineTransport)
                  Center(
                    child: IgnorePointer(
                      ignoring: !showHud,
                      child: AnimatedOpacity(
                        opacity: showHud ? 1 : 0,
                        duration: fadeDuration,
                        child: AnimatedScale(
                          scale: showHud ? 1 : 0.92,
                          duration: fadeDuration,
                          curve: Curves.easeOutCubic,
                          child: _buildCenterTransport(context, hud),
                        ),
                      ),
                    ),
                  ),

                // 6. Always-visible circular loading badge when HUD is hidden.
                if (loading && !showHud)
                  Center(
                    child: IgnorePointer(
                      child: Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .58),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: .16),
                          ),
                        ),
                        padding: const EdgeInsets.all(14),
                        child: CircularProgressIndicator(
                          strokeWidth: 3.2,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),

                // 7. Horizontal Drag-to-Seek OSD.
                if (_dragTargetPosMs != null)
                  Center(
                    child: IgnorePointer(
                      child: _MxSeekOsd(
                        target: _formatClock(_dragTargetPosMs!),
                        total: _formatClock(hud.durationMs),
                        deltaMs: _dragTargetPosMs! - _dragStartPosMs,
                        formatClock: _formatClock,
                      ),
                    ),
                  ),

                // 8. Left/Right Vertical Brightness & Volume Meter OSD.
                if (_meterFraction != null)
                  Align(
                    alignment: _meterBrightness
                        ? const Alignment(0.72, 0)
                        : const Alignment(-0.72, 0),
                    child: IgnorePointer(
                      child: _MxVerticalMeter(
                        icon: _meterBrightness
                            ? Icons.brightness_6_rounded
                            : _meterFraction! <= 0.001
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        fraction: _meterFraction!,
                      ),
                    ),
                  ),

                // 9. Mode Toast (Aspect Fit / Lock).
                if (_toastText != null)
                  Align(
                    alignment: const Alignment(0, -0.66),
                    child: IgnorePointer(
                      child: _MxFloatingToast(label: _toastText!),
                    ),
                  ),

                // 10. Floating Skip Section / Outro Auto-Advance Pill (visible even when HUD hidden).
                if (!_locked &&
                    _nextCountdownSec != null &&
                    !hud.ended &&
                    widget.nextEpisodeLabel != null &&
                    widget.onNextEpisode != null)
                  AnimatedPositioned(
                    duration: fadeDuration,
                    right: Space.md,
                    bottom: skipBottom,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FilledButton.icon(
                          onPressed: () {
                            _cancelNextCountdown();
                            widget.onNextEpisode?.call();
                          },
                          icon: const Icon(Icons.skip_next_rounded),
                          label: Text(
                            '${widget.nextEpisodeLabel!} · $_nextCountdownSec',
                          ),
                        ),
                        const SizedBox(width: Space.xs),
                        IconButton.filledTonal(
                          tooltip: s.cancel,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () =>
                              _cancelNextCountdown(userCancelled: true),
                        ),
                      ],
                    ),
                  )
                else if (!_locked &&
                    hud.skipKind.isNotEmpty &&
                    hud.skipEndMs > 0)
                  AnimatedPositioned(
                    duration: fadeDuration,
                    right: Space.md,
                    bottom: skipBottom,
                    child: _MxGlassPill(
                      key: _skipKey,
                      icon: Icons.skip_next_rounded,
                      label: switch (hud.skipKind) {
                        'intro' => s.listeningSkipIntro,
                        'recap' => s.listeningSkipRecap,
                        _ => s.listeningSkipOutro,
                      },
                      highlighted: true,
                      onTap: () =>
                          unawaited(widget.controls.seekTo(hud.skipEndMs)),
                    ),
                  ),

                // 11. Floating Error Card with Retry.
                if (hud.hasError)
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Container(
                        margin: const EdgeInsets.all(Space.lg),
                        padding: const EdgeInsets.all(Space.lg),
                        decoration: BoxDecoration(
                          color: const Color(0xE6141720),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: .14),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              color: Colors.white,
                              size: 32,
                            ),
                            const SizedBox(height: Space.sm),
                            Text(
                              s.videoNotPlayable,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: Space.md),
                            FilledButton.icon(
                              onPressed: () =>
                                  unawaited(widget.controls.retryPlayback()),
                              icon: const Icon(Icons.refresh_rounded),
                              label: Text(s.retry),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 12. Floating Bottom Control Deck.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    key: _deckKey,
                    ignoring: !showHud,
                    child: AnimatedOpacity(
                      opacity: showHud ? 1 : 0,
                      duration: fadeDuration,
                      child: _buildBottomDeck(
                        context,
                        hud,
                        docked: false,
                        inlineTransport: inlineTransport,
                      ),
                    ),
                  ),
                ),

                // 13. Floating Unlock Button when Screen-Locked.
                if (_locked && _showUnlock)
                  PositionedDirectional(
                    top: Space.md,
                    start: Space.md,
                    child: SafeArea(
                      child: _MxGlassPill(
                        icon: Icons.lock_rounded,
                        label: s.unlockApp,
                        highlighted: true,
                        onTap: () => _setLocked(false),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    VideoHudState hud, {
    required bool docked,
  }) {
    final s = context.l10n;
    final primary = Theme.of(context).colorScheme.primary;
    final compact = MediaQuery.sizeOf(context).width < 440;
    final activeTitle = widget.local && hud.localTitle.isNotEmpty
        ? hud.localTitle
        : widget.title;
    final detail = [
      if (widget.subtitle.isNotEmpty) widget.subtitle,
      if (hud.qualityLabel.isNotEmpty &&
          !widget.subtitle.contains(hud.qualityLabel))
        hud.qualityLabel,
    ].join(' · ');

    return Container(
      decoration: docked
          ? BoxDecoration(
              color: const Color(0xFF0A0C10),
              border: Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: .08)),
              ),
            )
          : const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xD6000000),
                  Color(0x70000000),
                  Colors.transparent,
                ],
                stops: [0.0, 0.65, 1.0],
              ),
            ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.xs,
            Space.xs,
            Space.sm,
            Space.sm,
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: s.back,
                onPressed: widget.onBack,
                color: Colors.white,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: Space.xs),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      activeTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (detail.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (hud.audioTracks.length > 1) _audioButton(s),
              if (widget.onEnterPip != null && !widget.audioOnly)
                _MxTopIconButton(
                  tooltip: s.videoCollapse,
                  icon: Icons.picture_in_picture_alt_rounded,
                  onPressed: widget.busy ? null : widget.onEnterPip,
                ),
              if (widget.onSources != null)
                _MxTopIconButton(
                  tooltip: widget.sourceCount > 0
                      ? '${s.sources} (${widget.sourceCount})'
                      : s.sources,
                  icon: Icons.layers_rounded,
                  selected: widget.sourcesLoading,
                  accent: primary,
                  onPressed: widget.busy ? null : widget.onSources,
                ),
              if (widget.onSubtitles != null)
                _MxTopIconButton(
                  tooltip: s.videoCaptions,
                  icon: widget.hasCaptions
                      ? Icons.closed_caption_rounded
                      : Icons.closed_caption_outlined,
                  selected: widget.hasCaptions,
                  accent: primary,
                  onPressed: widget.busy ? null : widget.onSubtitles,
                ),
              if (!compact && widget.onOfflineLibrary != null)
                _MxTopIconButton(
                  tooltip: s.videoOffline,
                  icon: Icons.video_library_outlined,
                  onPressed: widget.onOfflineLibrary,
                ),
              if (widget.onOptions != null && widget.hasOptions)
                _MxTopIconButton(
                  tooltip: s.videoRemoteControls,
                  icon: Icons.tune_rounded,
                  onPressed: widget.busy ? null : widget.onOptions,
                ),
              if (compact && widget.onOfflineLibrary != null)
                _MxTopIconButton(
                  tooltip: s.videoOffline,
                  icon: Icons.video_library_outlined,
                  onPressed: widget.onOfflineLibrary,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCenterTransport(BuildContext context, VideoHudState hud) {
    final s = context.l10n;
    final primary = Theme.of(context).colorScheme.primary;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final canSeek = hud.seekable && !hud.live && !widget.busy;

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.local && hud.localCount > 1) ...[
            _MxCircleButton(
              size: 46,
              tooltip: s.listeningPreviousFile,
              icon: Icons.skip_previous_rounded,
              iconSize: 24,
              onPressed: hud.localIndex > 0
                  ? () {
                      unawaited(widget.controls.stepLocalFile(-1));
                      _wakeHud();
                    }
                  : null,
            ),
            const SizedBox(width: Space.md),
          ],
          _MxCircleButton(
            size: 54,
            tooltip: s.videoRewind,
            icon: Icons.replay_10_rounded,
            iconSize: 28,
            onPressed: canSeek
                ? () {
                    unawaited(widget.controls.seekBy(-10000));
                    _wakeHud();
                  }
                : null,
          ),
          const SizedBox(width: Space.xl),
          SizedBox.square(
            dimension: 72,
            child: Material(
              color: primary,
              shape: const CircleBorder(),
              elevation: 8,
              shadowColor: primary.withValues(alpha: .55),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.busy
                    ? null
                    : () {
                        unawaited(widget.controls.togglePlayback());
                        _wakeHud();
                      },
                child: Tooltip(
                  message: hud.ended
                      ? s.videoReplay
                      : hud.playing
                      ? s.pause
                      : s.play,
                  child: SizedBox.expand(
                    child: _isLoading(hud)
                        ? Center(
                            child: SizedBox.square(
                              dimension: 34,
                              child: CircularProgressIndicator(
                                strokeWidth: 3.4,
                                color: onPrimary,
                              ),
                            ),
                          )
                        : Icon(
                            hud.ended
                                ? Icons.replay_rounded
                                : hud.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: onPrimary,
                            size: 40,
                          ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: Space.xl),
          _MxCircleButton(
            size: 54,
            tooltip: s.videoForward,
            icon: Icons.forward_10_rounded,
            iconSize: 28,
            onPressed: canSeek
                ? () {
                    unawaited(widget.controls.seekBy(10000));
                    _wakeHud();
                  }
                : null,
          ),
          if (widget.local && hud.localCount > 1) ...[
            const SizedBox(width: Space.md),
            _MxCircleButton(
              size: 46,
              tooltip: s.listeningNextFile,
              icon: Icons.skip_next_rounded,
              iconSize: 24,
              onPressed: hud.localIndex + 1 < hud.localCount
                  ? () {
                      unawaited(widget.controls.stepLocalFile(1));
                      _wakeHud();
                    }
                  : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _rotationButton(AppStrings s) => SizedBox.square(
    dimension: kMinInteractiveDimension,
    child: _MxTopIconButton(
      tooltip: _landscape ? s.videoRotatePortrait : s.videoRotateLandscape,
      icon: _landscape
          ? Icons.stay_current_portrait_rounded
          : Icons.stay_current_landscape_rounded,
      onPressed: widget.busy || _preferences?.savingVideoLandscape == true
          ? null
          : _rotate,
    ),
  );

  Widget _audioButton(AppStrings s) => _MxTopIconButton(
    tooltip: s.videoAudioTrack,
    icon: Icons.audiotrack_rounded,
    onPressed: widget.busy ? null : () => _openTrackSheet(audio: true),
  );

  Widget _buildBottomDeck(
    BuildContext context,
    VideoHudState hud, {
    required bool docked,
    bool inlineTransport = false,
  }) {
    final s = context.l10n;
    final primary = Theme.of(context).colorScheme.primary;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final posMs = (_scrubMs ?? hud.positionMs.toDouble()).round();
    final durMs = hud.durationMs;
    final remainingMs = (durMs - posMs).clamp(0, durMs);
    final canSeek = hud.seekable && !hud.live && durMs > 0 && !widget.busy;

    return Container(
      decoration: docked
          ? BoxDecoration(
              color: const Color(0xFF0A0C10),
              border: Border(
                top: BorderSide(color: Colors.white.withValues(alpha: .08)),
              ),
            )
          : const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [
                  Color(0xE8000000),
                  Color(0x88000000),
                  Colors.transparent,
                ],
                stops: [0.0, 0.68, 1.0],
              ),
            ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Space.md,
            docked ? Space.sm : Space.lg,
            Space.md,
            Space.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Next episode / Skip section pills in docked mode.
              if (docked && hud.skipKind.isNotEmpty && hud.skipEndMs > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.xs),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _MxGlassPill(
                      icon: Icons.skip_next_rounded,
                      label: switch (hud.skipKind) {
                        'intro' => s.listeningSkipIntro,
                        'recap' => s.listeningSkipRecap,
                        _ => s.listeningSkipOutro,
                      },
                      highlighted: true,
                      onTap: () =>
                          unawaited(widget.controls.seekTo(hud.skipEndMs)),
                    ),
                  ),
                ),
              if ((hud.ended || (docked && _nextCountdownSec != null)) &&
                  widget.nextEpisodeLabel != null &&
                  widget.onNextEpisode != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.sm),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.icon(
                        onPressed: () {
                          _cancelNextCountdown();
                          widget.onNextEpisode?.call();
                        },
                        icon: const Icon(Icons.skip_next_rounded),
                        label: Text(
                          _nextCountdownSec != null
                              ? '${widget.nextEpisodeLabel!} · $_nextCountdownSec'
                              : widget.nextEpisodeLabel!,
                        ),
                      ),
                      if (_nextCountdownSec != null) ...[
                        const SizedBox(width: Space.xs),
                        IconButton.filledTonal(
                          tooltip: s.cancel,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () =>
                              _cancelNextCountdown(userCancelled: true),
                        ),
                      ],
                    ],
                  ),
                ),

              // Row 1: MX Custom Scrubber with buffered range & chapter ticks.
              Directionality(
                textDirection: TextDirection.ltr,
                child: Row(
                  children: [
                    Text(
                      _formatClock(posMs),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: hud.live
                          ? Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.redAccent.withValues(
                                    alpha: .22,
                                  ),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: Colors.redAccent.withValues(
                                      alpha: .6,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  s.videoLive,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            )
                          : _MxSeekBar(
                              positionMs: posMs,
                              bufferedMs: hud.bufferedMs,
                              durationMs: durMs,
                              markers: widget.markers,
                              accent: primary,
                              enabled: canSeek,
                              dragging: _scrubMs != null,
                              onChangeStart: (v) {
                                _hudTimer?.cancel();
                                _scrubSession = _captureInteraction();
                                setState(() => _scrubMs = v);
                              },
                              onChanged: (v) {
                                if (_scrubSession != null) {
                                  setState(() => _scrubMs = v);
                                }
                              },
                              onChangeEnd: _finishScrub,
                              onCancel: _cancelGestures,
                            ),
                    ),
                    const SizedBox(width: Space.sm),
                    if (!hud.live)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () =>
                            setState(() => _showRemaining = !_showRemaining),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          child: Text(
                            _showRemaining
                                ? '−${_formatClock(remainingMs)}'
                                : _formatClock(durMs),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              const SizedBox(height: Space.xs),

              // Row 2: MX Utility & Transport Bar.
              LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        // Left group: Lock + (Docked transport) + Volume.
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _MxTopIconButton(
                              tooltip: s.chapterFilterLocked,
                              icon: Icons.lock_open_rounded,
                              onPressed: () => _setLocked(true),
                            ),
                            if (_canRotate && _video) _rotationButton(s),
                            if (inlineTransport &&
                                widget.local &&
                                hud.localCount > 1)
                              _buildCenterTransport(context, hud)
                            else if (docked || inlineTransport) ...[
                              _MxTopIconButton(
                                tooltip: s.videoRewind,
                                icon: Icons.replay_10_rounded,
                                onPressed: canSeek
                                    ? () => unawaited(
                                        widget.controls.seekBy(-10000),
                                      )
                                    : null,
                              ),
                              Tooltip(
                                message: hud.ended
                                    ? s.videoReplay
                                    : hud.playing
                                    ? s.pause
                                    : s.play,
                                child: SizedBox.square(
                                  dimension: Space.target,
                                  child: Material(
                                    color: primary,
                                    shape: const CircleBorder(),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: widget.busy
                                          ? null
                                          : () => unawaited(
                                              widget.controls.togglePlayback(),
                                            ),
                                      child: _isLoading(hud)
                                          ? Center(
                                              child: SizedBox.square(
                                                dimension: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2.6,
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onPrimary,
                                                    ),
                                              ),
                                            )
                                          : Icon(
                                              hud.ended
                                                  ? Icons.replay_rounded
                                                  : hud.playing
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onPrimary,
                                              size: 26,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                              _MxTopIconButton(
                                tooltip: s.videoForward,
                                icon: Icons.forward_10_rounded,
                                onPressed: canSeek
                                    ? () => unawaited(
                                        widget.controls.seekBy(10000),
                                      )
                                    : null,
                              ),
                            ],
                            _MxTopIconButton(
                              tooltip: hud.muted
                                  ? s.playerUnmute
                                  : s.playerMute,
                              icon: hud.muted || hud.volume == 0
                                  ? Icons.volume_off_rounded
                                  : hud.volume < 0.5
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded,
                              onPressed: () {
                                unawaited(widget.controls.setMuted(!hud.muted));
                                _wakeHud();
                              },
                            ),
                            if (wide)
                              SizedBox(
                                width: 96,
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3,
                                    activeTrackColor: Colors.white,
                                    inactiveTrackColor: Colors.white24,
                                    thumbColor: Colors.white,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                  ),
                                  child: Slider(
                                    value: hud.muted ? 0 : hud.volume,
                                    onChanged: (v) {
                                      unawaited(widget.controls.setVolume(v));
                                      _wakeHud();
                                    },
                                  ),
                                ),
                              ),
                            if (widget.local)
                              _MxTopIconButton(
                                tooltip: s.listeningChooseFiles,
                                icon: Icons.folder_open_rounded,
                                onPressed: () => unawaited(
                                  widget.controls.openLocalPicker(),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: Space.xs),

                        // Right group: Speed pill, Quality pill, Aspect Fit, Fullscreen.
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.theater && hud.audioTracks.length > 1)
                              _audioButton(s),
                            if (hud.supportsSpeed) ...[
                              _MxGlassPill(
                                label: _formatSpeed(hud.speed),
                                highlighted:
                                    (hud.speed - 1.0).abs() > 0.01 ||
                                    widget.audioBoost > 100 ||
                                    !widget.hardwareDecoding,
                                onTap: widget.busy ? null : _openSpeedSheet,
                              ),
                              const SizedBox(width: Space.xs),
                            ],
                            if (widget.onHardwareDecodingChanged != null &&
                                (!widget.hardwareDecoding ||
                                    widget.audioBoost > 100)) ...[
                              _MxGlassPill(
                                label: widget.audioBoost > 100
                                    ? '${widget.audioBoost}%'
                                    : VideoDecoderMode.sw.badge,
                                highlighted: true,
                                onTap: widget.busy ? null : _openSpeedSheet,
                              ),
                              const SizedBox(width: Space.xs),
                            ],
                            if (hud.qualities.length > 1) ...[
                              _MxGlassPill(
                                label:
                                    hud.qualities
                                        .where(
                                          (q) => q.id == hud.selectedQuality,
                                        )
                                        .firstOrNull
                                        ?.label ??
                                    s.videoAutomatic,
                                onTap: widget.busy
                                    ? null
                                    : () => _openTrackSheet(audio: false),
                              ),
                              const SizedBox(width: Space.xs),
                            ],
                            _MxTopIconButton(
                              tooltip: _fitLabel(s, _fit),
                              icon: _fitIcon(_fit),
                              onPressed: _cycleFit,
                            ),
                            if (widget.theater && widget.onSources != null)
                              _MxTopIconButton(
                                tooltip: widget.sourceCount > 0
                                    ? '${s.sources} (${widget.sourceCount})'
                                    : s.sources,
                                icon: Icons.layers_rounded,
                                selected: widget.sourcesLoading,
                                accent: primary,
                                onPressed: widget.busy
                                    ? null
                                    : widget.onSources,
                              ),
                            if (widget.theater && widget.onSubtitles != null)
                              _MxTopIconButton(
                                tooltip: s.videoCaptions,
                                icon: widget.hasCaptions
                                    ? Icons.closed_caption_rounded
                                    : Icons.closed_caption_outlined,
                                selected: widget.hasCaptions,
                                accent: primary,
                                onPressed: widget.busy
                                    ? null
                                    : widget.onSubtitles,
                              ),
                            if (widget.theater &&
                                widget.onOptions != null &&
                                widget.hasOptions)
                              _MxTopIconButton(
                                tooltip: s.videoRemoteControls,
                                icon: Icons.tune_rounded,
                                onPressed: widget.busy
                                    ? null
                                    : widget.onOptions,
                              ),
                            if (widget.onToggleTheater != null)
                              _MxTopIconButton(
                                tooltip: widget.theater
                                    ? s.videoCollapse
                                    : s.videoExpand,
                                icon: widget.theater
                                    ? Icons.fullscreen_exit_rounded
                                    : Icons.fullscreen_rounded,
                                onPressed: () {
                                  widget.onToggleTheater?.call();
                                  _wakeHud();
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MxSeekBar extends StatelessWidget {
  const _MxSeekBar({
    required this.positionMs,
    required this.bufferedMs,
    required this.durationMs,
    required this.markers,
    required this.accent,
    required this.enabled,
    required this.dragging,
    required this.onCancel,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final int positionMs;
  final int bufferedMs;
  final int durationMs;
  final List<PlaybackMarker> markers;
  final Color accent;
  final bool enabled;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd, onCancel;
  final bool dragging;

  double _valueFor(Offset local, double width) {
    if (width <= 0 || durationMs <= 0) return 0;
    final frac = (local.dx / width).clamp(0.0, 1.0);
    return frac * durationMs;
  }

  @override
  Widget build(BuildContext context) {
    final dur = durationMs;
    final played = dur > 0 ? (positionMs / dur).clamp(0.0, 1.0) : 0.0;
    final buffered = dur > 0 ? (bufferedMs / dur).clamp(0.0, 1.0) : 0.0;

    return Semantics(
      slider: true,
      label: context.l10n.playerPosition,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return Listener(
            onPointerCancel: (_) => onCancel(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: enabled
                  ? (d) => onChangeStart(_valueFor(d.localPosition, width))
                  : null,
              onHorizontalDragUpdate: enabled
                  ? (d) => onChanged(_valueFor(d.localPosition, width))
                  : null,
              onHorizontalDragEnd: enabled ? (_) => onChangeEnd() : null,
              onHorizontalDragCancel: enabled ? onCancel : null,
              onTapUp: enabled
                  ? (d) {
                      onChangeStart(_valueFor(d.localPosition, width));
                      onChangeEnd();
                    }
                  : null,
              child: SizedBox(
                height: 36,
                child: CustomPaint(
                  painter: _MxSeekBarPainter(
                    played: played,
                    buffered: buffered,
                    durationMs: dur,
                    markers: markers,
                    accent: accent,
                    dragging: dragging,
                    enabled: enabled,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MxSeekBarPainter extends CustomPainter {
  const _MxSeekBarPainter({
    required this.played,
    required this.buffered,
    required this.durationMs,
    required this.markers,
    required this.accent,
    required this.dragging,
    required this.enabled,
  });

  final double played;
  final double buffered;
  final int durationMs;
  final List<PlaybackMarker> markers;
  final Color accent;
  final bool dragging;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final trackH = dragging ? 6.0 : 4.0;
    final radius = Radius.circular(trackH / 2);

    final baseRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, cy - trackH / 2, size.width, trackH),
      radius,
    );
    canvas.drawRRect(
      baseRect,
      Paint()..color = Colors.white.withValues(alpha: enabled ? .24 : .12),
    );

    if (buffered > 0) {
      final bufRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, cy - trackH / 2, size.width * buffered, trackH),
        radius,
      );
      canvas.drawRRect(
        bufRect,
        Paint()..color = Colors.white.withValues(alpha: .44),
      );
    }

    if (played > 0) {
      final playRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, cy - trackH / 2, size.width * played, trackH),
        radius,
      );
      canvas.drawRRect(playRect, Paint()..color = accent);
    }

    if (durationMs > 0 && markers.isNotEmpty) {
      final tickPaint = Paint()..color = Colors.white.withValues(alpha: .72);
      for (final m in markers.take(64)) {
        final x = (m.startMs / durationMs).clamp(0.0, 1.0) * size.width;
        canvas.drawRect(
          Rect.fromCenter(center: Offset(x, cy), width: 2, height: trackH + 2),
          tickPaint,
        );
      }
    }

    if (enabled) {
      final thumbX = (size.width * played).clamp(0.0, size.width);
      final thumbR = dragging ? 9.0 : 7.0;
      canvas.drawCircle(
        Offset(thumbX, cy),
        thumbR + 3,
        Paint()..color = accent.withValues(alpha: dragging ? .38 : .22),
      );
      canvas.drawCircle(Offset(thumbX, cy), thumbR, Paint()..color = accent);
      canvas.drawCircle(
        Offset(thumbX, cy),
        thumbR - 2.4,
        Paint()..color = Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_MxSeekBarPainter old) =>
      old.played != played ||
      old.buffered != buffered ||
      old.dragging != dragging ||
      old.enabled != enabled ||
      old.accent != accent ||
      old.durationMs != durationMs ||
      !identical(old.markers, markers);
}

class _MxTopIconButton extends StatelessWidget {
  const _MxTopIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.selected = false,
    this.accent,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool selected;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final active = selected
        ? (accent ?? Theme.of(context).colorScheme.primary)
        : null;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        foregroundColor: active ?? Colors.white,
        backgroundColor: active != null
            ? active.withValues(alpha: .22)
            : Colors.transparent,
        disabledForegroundColor: Colors.white38,
      ),
      icon: Icon(icon, size: 22),
    );
  }
}

class _MxCircleButton extends StatelessWidget {
  const _MxCircleButton({
    required this.size,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
  });

  final double size;
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: Material(
        color: const Color(0x9E101218),
        shape: CircleBorder(
          side: BorderSide(color: Colors.white.withValues(alpha: .16)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: Tooltip(
            message: tooltip,
            child: Icon(
              icon,
              size: iconSize,
              color: onPressed == null ? Colors.white38 : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _MxGlassPill extends StatelessWidget {
  const _MxGlassPill({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.highlighted = false,
  });

  final String label;
  final IconData? icon;
  final bool highlighted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: highlighted
          ? primary.withValues(alpha: .28)
          : Colors.white.withValues(alpha: .12),
      shape: StadiumBorder(
        side: BorderSide(
          color: highlighted
              ? primary.withValues(alpha: .82)
              : Colors.white.withValues(alpha: .2),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 17, color: Colors.white),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MxVerticalMeter extends StatelessWidget {
  const _MxVerticalMeter({required this.icon, required this.fraction});

  final IconData icon;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final pct = (fraction * 100).round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xCC0C0E14),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: .16)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 22),
          const SizedBox(height: 10),
          SizedBox(
            width: 6,
            height: 112,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  Container(color: Colors.white24),
                  FractionallySizedBox(
                    heightFactor: fraction.clamp(0.0, 1.0),
                    widthFactor: 1,
                    child: Container(color: primary),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '$pct%',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _MxSeekOsd extends StatelessWidget {
  const _MxSeekOsd({
    required this.target,
    required this.total,
    required this.deltaMs,
    required this.formatClock,
  });

  final String target;
  final String total;
  final int deltaMs;
  final String Function(int) formatClock;

  @override
  Widget build(BuildContext context) {
    final sign = deltaMs >= 0 ? '+' : '−';
    final deltaText = '$sign${formatClock(deltaMs.abs())}';
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xD90C0E14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: .16)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$target / $total',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            deltaText,
            style: TextStyle(
              color: primary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _MxFloatingToast extends StatelessWidget {
  const _MxFloatingToast({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
    decoration: BoxDecoration(
      color: const Color(0xD60C0E14),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: Colors.white.withValues(alpha: .16)),
    ),
    child: Text(
      label,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _MxSpeedSheet extends StatefulWidget {
  const _MxSpeedSheet({
    required this.initial,
    required this.rates,
    required this.title,
    this.audioBoost = 100,
    this.onAudioBoostChanged,
    this.hardwareDecoding = true,
    this.onHardwareDecodingChanged,
    this.playerBackend = VideoPlayerBackend.native,
    this.onPlayerBackendChanged,
    this.onRememberIntro,
    this.autoSkipIntro = false,
    this.onAutoSkipIntroChanged,
  });

  final double initial;
  final List<double> rates;
  final String title;
  final int audioBoost;
  final ValueChanged<int>? onAudioBoostChanged;
  final bool hardwareDecoding;
  final ValueChanged<bool>? onHardwareDecodingChanged;
  final VideoPlayerBackend playerBackend;
  final ValueChanged<VideoPlayerBackend>? onPlayerBackendChanged;
  final VoidCallback? onRememberIntro;
  final bool autoSkipIntro;
  final ValueChanged<bool>? onAutoSkipIntroChanged;

  @override
  State<_MxSpeedSheet> createState() => _MxSpeedSheetState();
}

class _MxSpeedSheetState extends State<_MxSpeedSheet> {
  late double _value = widget.initial.clamp(0.5, 2.0);
  late int _boost = widget.audioBoost.clamp(100, 200);
  late bool _hwDec = widget.hardwareDecoding;
  late VideoPlayerBackend _backend = widget.playerBackend;
  late bool _autoSkip = widget.autoSkipIntro;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          Space.page,
          Space.md,
          Space.page,
          Space.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(widget.title, style: theme.textTheme.titleMedium),
                const Spacer(),
                Text(
                  '${_value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
            Slider(
              value: _value,
              min: 0.5,
              max: 2.0,
              divisions: 6,
              onChanged: (v) => setState(() => _value = v),
              onChangeEnd: (v) => Navigator.of(context).pop(v),
            ),
            const SizedBox(height: Space.xs),
            Wrap(
              spacing: Space.xs,
              runSpacing: Space.xs,
              children: [
                for (final rate in widget.rates)
                  ChoiceChip(
                    label: Text(
                      '${rate == rate.roundToDouble() ? rate.toStringAsFixed(1) : rate}×',
                    ),
                    selected: (_value - rate).abs() < 0.01,
                    onSelected: (_) => Navigator.of(context).pop(rate),
                  ),
              ],
            ),
            if (widget.onAudioBoostChanged != null) ...[
              const SizedBox(height: Space.md),
              Row(
                children: [
                  const Icon(Icons.volume_up_rounded, size: 18),
                  const SizedBox(width: Space.xs),
                  Text(
                    '$_boost%',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: _boost > 100 ? theme.colorScheme.primary : null,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.xs),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [
                  for (final step in videoAudioBoostSteps)
                    ChoiceChip(
                      label: Text('$step%'),
                      selected: _boost == step,
                      onSelected: (_) {
                        setState(() => _boost = step);
                        widget.onAudioBoostChanged?.call(step);
                      },
                    ),
                ],
              ),
            ],
            if (widget.onHardwareDecodingChanged != null &&
                _backend == VideoPlayerBackend.native) ...[
              const SizedBox(height: Space.md),
              Row(
                children: [
                  const Icon(Icons.memory_rounded, size: 18),
                  const SizedBox(width: Space.sm),
                  for (final mode in VideoDecoderMode.values) ...[
                    ChoiceChip(
                      label: Text(mode.badge),
                      selected:
                          (mode == VideoDecoderMode.hw) == _hwDec,
                      onSelected: (_) {
                        final next = mode == VideoDecoderMode.hw;
                        setState(() => _hwDec = next);
                        widget.onHardwareDecodingChanged?.call(next);
                      },
                    ),
                    const SizedBox(width: Space.xs),
                  ],
                ],
              ),
            ],
            if (widget.onPlayerBackendChanged != null) ...[
              const SizedBox(height: Space.md),
              Row(
                children: [
                  const Icon(Icons.smart_display_outlined, size: 18),
                  const SizedBox(width: Space.xs),
                  Text(
                    context.l10n.videoPlayer,
                    style: theme.textTheme.titleSmall,
                  ),
                ],
              ),
              const SizedBox(height: Space.xs),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [
                  for (final backend in VideoPlayerBackend.values)
                    ChoiceChip(
                      label: Text(backend.label),
                      selected: _backend == backend,
                      onSelected: (_) {
                        if (_backend == backend) return;
                        setState(() => _backend = backend);
                        widget.onPlayerBackendChanged?.call(backend);
                      },
                    ),
                ],
              ),
            ],
            if (widget.onAutoSkipIntroChanged != null ||
                widget.onRememberIntro != null) ...[
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [
                  if (widget.onAutoSkipIntroChanged != null)
                    FilterChip(
                      avatar: const Icon(Icons.fast_forward_rounded, size: 18),
                      label: Text(
                        '${context.l10n.videoAutomatic} · ${context.l10n.listeningSkipIntro}',
                      ),
                      selected: _autoSkip,
                      onSelected: (next) {
                        setState(() => _autoSkip = next);
                        widget.onAutoSkipIntroChanged?.call(next);
                      },
                    ),
                  if (widget.onRememberIntro != null)
                    ActionChip(
                      avatar: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: Text(context.l10n.listeningSkipIntro),
                      onPressed: () {
                        widget.onRememberIntro?.call();
                        Navigator.of(context).pop();
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MxTrackPickerSheet extends StatelessWidget {
  const _MxTrackPickerSheet({
    required this.title,
    required this.items,
    required this.selected,
  });

  final String title;
  final List<VideoHudTrack> items;
  final String selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(
          Space.page,
          Space.md,
          Space.page,
          Space.lg,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: Space.sm),
            child: Text(title, style: theme.textTheme.titleMedium),
          ),
          for (final item in items)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: Space.xs),
              shape: RoundedRectangleBorder(borderRadius: Space.control),
              title: Text(item.label),
              trailing: item.id == selected
                  ? Icon(Icons.check_rounded, color: theme.colorScheme.primary)
                  : null,
              selected: item.id == selected,
              onTap: () => Navigator.of(context).pop(item.id),
            ),
        ],
      ),
    );
  }
}
