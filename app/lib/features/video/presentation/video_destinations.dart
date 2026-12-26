import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../domain/video_destination.dart';
import '../video_services.dart';
import 'video_timeline.dart' show playbackTime;

bool canShareVideo(BuildContext context, PlaybackEdition? edition) =>
    videoDestinations != null &&
    edition != null &&
    edition.castAllowed &&
    !edition.live &&
    !edition.adaptive &&
    !edition.deferred &&
    edition.format != null &&
    SecurityScope.maybeOf(context)?.sealed == false &&
    ReadingScope.maybeOf(context)?.incognito == false;

/// Returns true only for an explicit return to playback after revocation.
Future<bool> showVideoDestinations(
  BuildContext context, {
  required PlaybackLease lease,
  required PlaybackEdition edition,
  required int positionMs,
}) async {
  final client = videoDestinations;
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  if (client == null ||
      security == null ||
      reading == null ||
      lease.closing ||
      !canShareVideo(context, edition)) {
    return false;
  }
  ModalRoute<dynamic>? route;
  final session = security.coverSession;
  final start = edition.seekable && positionMs > 0 ? positionMs : 0;
  Future<VideoDestination>? pending;
  Future<bool>? closing;
  bool active() =>
      context.mounted &&
      closing == null &&
      !lease.closing &&
      session == security.coverSession &&
      !security.sealed &&
      !reading.incognito;

  Future<bool> revoke() async {
    final request = pending;
    if (request == null) return true;
    final VideoDestination destination;
    try {
      destination = await request;
    } catch (_) {
      // Failed launches are revoked inside the native adapter.
      return !lease.closing;
    }
    try {
      await destination.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  void dismiss() {
    closing ??= revoke();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final modal = route;
      if (modal != null && modal.isActive) modal.navigator?.removeRoute(modal);
    });
  }

  void privacyChanged() {
    if (!active()) dismiss();
  }

  security.addListener(privacyChanged);
  reading.addListener(privacyChanged);
  bool resume = false;
  bool revoked = false;
  try {
    resume =
        await sheet<bool>(
          context,
          Builder(
            builder: (dialog) {
              route = ModalRoute.of(dialog);
              if (!active() ||
                  !identical(security, SecurityScope.maybeOf(dialog)) ||
                  !identical(reading, ReadingScope.maybeOf(dialog))) {
                dismiss();
                return const SizedBox.shrink();
              }
              return _Destinations(
                edition: edition,
                positionMs: start,
                active: active,
                windows: client.windows,
                open: (deviceUrl) => pending = client.open(
                  lease: lease,
                  audioOnly: edition.audioOnly,
                  positionMs: start,
                  deviceUrl: deviceUrl,
                  approved: () => active() && route?.isCurrent == true,
                ),
              );
            },
          ),
        ) ==
        true;
  } finally {
    security.removeListener(privacyChanged);
    reading.removeListener(privacyChanged);
    revoked = await (closing ??= revoke());
  }
  if (!context.mounted ||
      security.sealed ||
      reading.incognito ||
      session != security.coverSession) {
    return false;
  }
  if (!revoked) notify(context, context.l10n.videoUnavailable);
  return resume && revoked && !lease.closing;
}

enum _Target { external, cast }

class _Destinations extends StatefulWidget {
  const _Destinations({
    required this.edition,
    required this.positionMs,
    required this.active,
    required this.windows,
    required this.open,
  });
  final PlaybackEdition edition;
  final int positionMs;
  final bool Function() active;
  final bool windows;
  final Future<VideoDestination> Function(String?) open;

  @override
  State<_Destinations> createState() => _DestinationsState();
}

class _DestinationsState extends State<_Destinations>
    with WidgetsBindingObserver {
  final _device = TextEditingController();
  _Target? _target;
  VideoDestination? _destination;
  DestinationIssue? _error;
  Timer? _timeout;
  Timer? _claim;
  bool _checking = false;
  bool _ending = false;
  bool _ended = false;
  bool _busy = false;
  bool _approved = false;
  bool _leaving = false;
  bool get _cast => _target == _Target.cast;
  bool get _visible =>
      mounted &&
      !_leaving &&
      widget.active() &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _finish(false);
    if (state == AppLifecycleState.resumed) unawaited(_refreshStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timeout?.cancel();
    _claim?.cancel();
    _device.dispose();
    super.dispose();
  }

  void _select(_Target? value) {
    if (!_visible || _busy || _ending || _destination != null) return;
    _device.clear();
    setState(() {
      _approved = false;
      _target = value;
      _error = null;
      _ended = false;
    });
  }

  void _finish(bool resume) {
    if (_visible) {
      _leaving = true;
      Navigator.of(context).pop(resume);
    }
  }

  /// The native chooser can be dismissed without selecting a player. Read
  /// local lease state once at the claim deadline and on resume, never poll.
  Future<void> _refreshStatus() async {
    final destination = _destination;
    if (!_visible || destination == null || _checking || _ending || _busy) {
      return;
    }
    setState(() => _checking = true);
    try {
      await destination.ensureActive();
    } on DestinationFailure {
      await _end(destination);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _end(VideoDestination destination) async {
    if (!mounted || _ending || !identical(destination, _destination)) return;
    _timeout?.cancel();
    _claim?.cancel();
    setState(() => _ending = true);
    try {
      await destination.close();
    } on DestinationFailure {
      // The outer finally awaits the same revocation and handles retirement.
      _finish(false);
      return;
    }
    if (!mounted) return;
    setState(() {
      _destination = null;
      _target = null;
      _error = null;
      _ended = true;
      _ending = false;
      _busy = false;
    });
  }

  Future<void> _open() async {
    if (!_visible ||
        !_approved ||
        _busy ||
        _ending ||
        _destination != null ||
        _target == null) {
      return;
    }
    final device = _cast ? _device.text.trim() : null;
    if (device != null && device.isEmpty) {
      setState(() => _error = DestinationIssue.invalid);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _approved = false;
      _error = null;
    });
    try {
      final destination = await widget.open(device);
      if (!_visible) {
        // The parent awaits the same revocation if the sheet was dismissed.
        await destination.close();
        return;
      }
      _device.clear();
      _destination = destination;
      _claim = Timer(const Duration(seconds: 61), _refreshStatus);
      _timeout = Timer(
        _cast ? const Duration(hours: 2) : const Duration(minutes: 15),
        () => _end(destination),
      );
    } on DestinationFailure catch (failure) {
      _error = failure.issue;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(bool playing) async {
    final destination = _destination;
    if (!_visible ||
        destination == null ||
        !_cast ||
        _busy ||
        _checking ||
        _ending) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await destination.setPlaying(playing);
    } on DestinationFailure catch (failure) {
      if (failure.issue == DestinationIssue.expired ||
          failure.issue == DestinationIssue.permission) {
        await _end(destination);
      } else if (identical(destination, _destination)) {
        _error = failure.issue;
      }
    } finally {
      if (mounted && identical(destination, _destination)) {
        setState(() => _busy = false);
      }
    }
  }

  String _message(AppStrings s, DestinationIssue issue) => switch (issue) {
    DestinationIssue.invalid when _cast => s.videoCastInvalid,
    DestinationIssue.expired => s.videoExpired,
    DestinationIssue.permission => s.videoPermission,
    DestinationIssue.busy => s.videoBusy,
    DestinationIssue.unsupported => s.videoUnsupported,
    DestinationIssue.player when widget.windows => s.videoExternalWindowsError,
    DestinationIssue.player => s.videoExternalError,
    _ => _cast ? s.videoCastError : s.videoUnavailable,
  };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final external = widget.windows ? s.videoExternalWindows : s.videoExternal;
    final sharing = _destination != null;
    final item = widget.edition;
    final track = [
      if (item.label.isNotEmpty) item.label,
      ?item.language,
      if (item.format case final format?) format.toUpperCase(),
    ].join(' · ');
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          sharing ? s.videoRemoteControls : s.videoDestinations,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: Space.md),
        if (track.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              item.audioOnly ? Icons.audiotrack : Icons.movie_outlined,
            ),
            title: Text(s.videoNowPlaying),
            subtitle: Text(track, maxLines: 3, overflow: TextOverflow.ellipsis),
          ),
        if (!sharing && _target != null && widget.positionMs > 0)
          Text(s.offlineMediaResumeAt(playbackTime(s, widget.positionMs))),
        if (_ended)
          Semantics(
            liveRegion: true,
            child: Text(
              s.videoDestinationEnded,
              style: theme.textTheme.bodyLarge,
            ),
          ),
        if (_target == null)
          SettingsGroup(
            children: [
              ActionTile(
                icon: Icons.open_in_new_rounded,
                title: external,
                subtitle: s.videoExternalHint,
                onTap: () => _select(_Target.external),
              ),
              ActionTile(
                icon: Icons.cast_rounded,
                title: s.videoCast,
                subtitle: s.videoCastHint,
                onTap: () => _select(_Target.cast),
              ),
            ],
          )
        else ...[
          const Divider(),
          Text(
            _cast ? s.videoCast : external,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: Space.sm),
          if (sharing) ...[
            Text(s.videoRemoteNotice),
            if (_cast)
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy || _checking || _ending
                        ? null
                        : () => _play(true),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(s.play),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _busy || _checking || _ending
                        ? null
                        : () => _play(false),
                    icon: const Icon(Icons.pause_rounded),
                    label: Text(s.pause),
                  ),
                ],
              ),
          ] else ...[
            if (_cast) ...[
              Text(s.videoCastHint),
              const SizedBox(height: Space.md),
              TextField(
                controller: _device,
                maxLength: 560,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                onChanged: (_) => setState(() {
                  _approved = false;
                  _error = null;
                }),
                decoration: InputDecoration(
                  labelText: s.videoCastAddress,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_cast ? s.videoCastConfirm : s.videoExternalHint),
              value: _approved,
              onChanged: _busy || (_cast && _device.text.trim().isEmpty)
                  ? null
                  : (value) => setState(() => _approved = value == true),
            ),
          ],
          const SizedBox(height: Space.sm),
          Text(s.videoDestinationLockHint, style: theme.textTheme.bodySmall),
        ],
        if (_error case final issue?) ...[
          const SizedBox(height: Space.md),
          Text(
            _message(s, issue),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        if (_busy || _ending) const LinearProgressIndicator(),
        const SizedBox(height: Space.lg),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            if (_target == null || sharing)
              TextButton(
                onPressed: () => _finish(true),
                child: Text(s.videoResumeHere),
              ),
            if (sharing || _busy)
              FilledButton.icon(
                onPressed: () => _finish(false),
                icon: const Icon(Icons.stop_rounded),
                label: Text(s.videoStopSharing),
              )
            else if (_target != null) ...[
              TextButton(onPressed: () => _select(null), child: Text(s.cancel)),
              FilledButton(
                onPressed: _approved ? _open : null,
                child: Text(_cast ? s.videoCast : external),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
