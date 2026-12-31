import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../video_services.dart';
import 'video_surface.dart';
import 'video_timeline.dart';

/// The lease owns the remote sheet. Only a single cropped frame is kept here.
class VideoStoryboardSheet extends StatefulWidget {
  const VideoStoryboardSheet({
    super.key,
    required this.lease,
    required this.controls,
    required this.intervalMs,
    required this.seekable,
    required this.active,
  });

  final PlaybackLease lease;
  final VideoControls controls;
  final int intervalMs;
  final bool seekable;
  final bool Function() active;

  @override
  State<VideoStoryboardSheet> createState() => _VideoStoryboardSheetState();
}

class _VideoStoryboardSheetState extends State<VideoStoryboardSheet>
    with WidgetsBindingObserver {
  MemoryImage? _image;
  ModalRoute<dynamic>? _route;
  Timer? _settle;
  int _shown = -1;
  int _position = 0;
  int _duration = 0;
  bool _started = false;
  bool _loading = false;
  bool _failed = false;
  bool _retired = false;

  int get _frame => _position ~/ widget.intervalMs;
  bool get _current => _image != null && _shown == _frame;
  bool get _active =>
      mounted &&
      !_retired &&
      _route?.isCurrent == true &&
      !widget.lease.closing &&
      widget.active();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (SecurityScope.maybeOf(context)?.sealed == true ||
        widget.lease.closing ||
        widget.intervalMs <= 0 ||
        !widget.active()) {
      _retire();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_retired && state == AppLifecycleState.detached) setState(_retire);
  }

  @override
  void didUpdateWidget(VideoStoryboardSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.lease, oldWidget.lease) ||
        !identical(widget.controls, oldWidget.controls) ||
        widget.intervalMs != oldWidget.intervalMs ||
        widget.seekable != oldWidget.seekable) {
      _retire();
    }
  }

  void _discard() {
    _settle?.cancel();
    unawaited(_image?.evict());
    _image = null;
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _discard();
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _discard();
    super.dispose();
  }

  Future<void> _start() async {
    if (!_active || _started) return;
    setState(() => _started = true);
    // A single poster uses the maximum interval and has no scrubber.
    if (widget.seekable && widget.intervalMs < 0xffffffff) {
      try {
        final sample = await widget.controls.playbackWindow();
        if (!_active) return;
        if (sample.durationMs > 1) {
          _duration = sample.durationMs;
          _position = sample.positionMs.clamp(0, _duration - 1).toInt();
        }
      } catch (_) {
        // The first preview still works before decoder metadata is available.
      }
    }
    await _request();
  }

  void _move(double value) {
    if (!_active || !widget.seekable || _duration <= 1) return;
    final previous = _frame;
    setState(() {
      _position = value.round().clamp(0, _duration - 1);
      if (_frame != previous) _failed = false;
    });
    if (_frame == previous) return;
    _settle?.cancel();
    if (!_current) {
      _settle = Timer(const Duration(milliseconds: 180), _request);
    }
  }

  Future<void> _request() async {
    if (!_active || _loading || _current || _failed) return;
    _loading = true;
    final frame = _frame;
    try {
      final bytes = await subtitleReader.storyboardFrame(
        widget.lease.address,
        _position,
      );
      if (!_active || frame != _frame) return;
      unawaited(_image?.evict());
      setState(() {
        _shown = frame;
        _image = MemoryImage(bytes);
      });
    } catch (_) {
      if (_active && frame == _frame) setState(() => _failed = true);
    } finally {
      _loading = false;
      // Only the latest settled request can follow an in-flight crop.
      if (_active && !_failed && !_current && _settle?.isActive != true) {
        unawaited(_request());
      }
    }
  }

  void _retry() {
    if (!_active || _loading) return;
    _discard();
    setState(() {
      _failed = false;
      _shown = -1;
    });
    unawaited(_request());
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return const SizedBox.shrink();
    final s = context.l10n;
    final theme = Theme.of(context);
    final unavailable = SingleChildScrollView(
      primary: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(s.videoPreviewUnavailable, textAlign: TextAlign.center),
          TextButton.icon(
            onPressed: _retry,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.retry),
          ),
        ],
      ),
    );
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(s.videoStoryboard, style: theme.textTheme.titleLarge),
            ),
            IconButton(
              tooltip: s.close,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
        const SizedBox(height: Space.md),
        if (!_started)
          Center(
            child: FilledButton.icon(
              onPressed: _start,
              icon: const Icon(Icons.image_outlined),
              label: Text(s.videoLoadPreview),
            ),
          )
        else ...[
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Material(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: Space.control,
                  clipBehavior: Clip.antiAlias,
                  child: _failed
                      ? Center(child: unavailable)
                      : !_current
                      ? const Center(child: CircularProgressIndicator())
                      : Image(
                          image: _image!,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.low,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => Center(child: unavailable),
                        ),
                ),
              ),
            ),
          ),
          if (!widget.seekable)
            Text(s.videoNoSeek, textAlign: TextAlign.center),
          if (widget.seekable && _duration > 1) ...[
            const SizedBox(height: Space.md),
            Text(
              '${playbackTime(s, _position)} / ${playbackTime(s, _duration)}',
              style: theme.textTheme.labelLarge,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
            ),
            Semantics(
              label: s.videoPreviewPosition,
              child: Slider(
                value: _position.toDouble(),
                max: (_duration - 1).toDouble(),
                semanticFormatterCallback: (v) => playbackTime(s, v.round()),
                onChanged: _move,
                onChangeEnd: (_) {
                  _settle?.cancel();
                  unawaited(_request());
                },
              ),
            ),
            Center(
              child: FilledButton.icon(
                onPressed: _current
                    ? () {
                        if (_active && widget.seekable && _current) {
                          Navigator.pop(context, _position);
                        }
                      }
                    : null,
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(s.videoSeekHere),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
