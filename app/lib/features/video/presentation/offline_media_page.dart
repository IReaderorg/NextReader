import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../domain/offline_media.dart';
import '../video_services.dart';

/// Browsing the saved library never opens the provider. Only a selected
/// edition with a live, reviewed lease can start or resume a transfer.
class OfflineMediaPage extends StatefulWidget {
  const OfflineMediaPage({
    super.key,
    required this.open,
    this.current,
    this.title,
    this.host,
  });

  final PlaybackLease? current;
  final String? title, host;
  final Future<void> Function(MediaFile, PlaybackLease) open;

  @override
  State<OfflineMediaPage> createState() => _OfflineMediaPageState();
}

class _OfflineMediaPageState extends State<OfflineMediaPage> {
  Timer? _timer;
  bool _blocked = true;
  bool _working = false;
  bool _listing = false;
  int _revision = 0;
  List<MediaFile>? _items;
  MediaFile? _matching;
  FileIssue? _issue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disabled = SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito != false;
    if (_blocked == disabled) return;
    _blocked = disabled;
    _revision++;
    _timer?.cancel();
    _items = null;
    _matching = null;
    _working = _listing = false;
    _issue = null;
    if (!disabled) unawaited(_refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  bool _active(int revision) => mounted && !_blocked && _revision == revision;

  Future<void> _refresh() async {
    if (_listing || _blocked || _working) return;
    _timer?.cancel();
    final revision = _revision;
    _listing = true;
    try {
      final current = widget.current;
      final rows = await mediaDownloads.list();
      if (!_active(revision)) return;
      MediaFile? found;
      FileIssue? issue;
      if (current != null) {
        try {
          found = await mediaDownloads.matching(current);
        } on OfflineMediaError catch (error) {
          issue = error.issue;
        }
      }
      if (!_active(revision)) return;
      setState(() {
        _items = rows;
        _matching = found;
        _issue = issue;
      });
      if (rows.any((row) => row.state == FileState.downloading)) {
        _timer = Timer(const Duration(seconds: 1), _refresh);
      }
    } catch (error) {
      if (_active(revision)) {
        setState(() => _issue =
            error is OfflineMediaError ? error.issue : FileIssue.storage);
      }
    } finally {
      if (_active(revision)) _listing = false;
    }
  }

  Future<void> _act(Future<void> Function(int) action) async {
    if (_working || _blocked) return;
    _timer?.cancel();
    final revision = ++_revision;
    setState(() {
      _listing = false;
      _working = true;
    });
    try {
      await action(revision);
    } catch (error) {
      if (_active(revision)) {
        final issue = error is OfflineMediaError ? error.issue : FileIssue.storage;
        notify(context, _error(context.l10n, issue));
      }
    } finally {
      if (_active(revision)) {
        setState(() => _working = false);
        unawaited(_refresh());
      }
    }
  }

  Future<void> _save() => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.videoSaveOffline,
      s.videoOfflineConsent(widget.host!),
      action: _matching == null ? s.download : s.resume,
    );
    if (!approved || !_active(revision)) return;
    await mediaDownloads.save(
      current: widget.current!,
      title: widget.title!,
      resumeId: _matching?.id,
      approved: () => approved && mounted && !_blocked,
    );
  });

  Future<void> _play(MediaFile item) => _act((revision) async {
    final lease = await mediaDownloads.play(item.id);
    try {
      if (_active(revision)) await widget.open(item, lease);
    } finally {
      await lease.close();
    }
  });

  Future<void> _remove(MediaFile item) => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context, s.remove, s.videoOfflineRemove(item.title), action: s.remove,
    );
    if (approved && _active(revision)) await mediaDownloads.remove(item.id);
  });

  String _error(AppStrings s, FileIssue issue) => switch (issue) {
    FileIssue.expired => s.videoExpired,
    FileIssue.permission => s.videoPermission,
    FileIssue.changed => s.videoOfflineChanged,
    FileIssue.network => s.videoUnavailable,
    FileIssue.unsupported => s.videoOfflineUnsupported,
    FileIssue.limit => s.videoOfflineLimit,
    FileIssue.busy => s.videoBusy,
    FileIssue.storage => s.videoOfflineFailed,
  };

  Widget _item(MediaFile item) {
    final s = context.l10n;
    final live = item.state == FileState.downloading;
    final ready = item.state == FileState.ready;
    final progress = item.total > 0
        ? (item.received / item.total).clamp(0.0, 1.0)
        : null;
    String mib(int n) => s.formatNumber((n / (1024 * 1024)).ceil());
    return Column(
      children: [
        ListTile(
          leading: Icon(item.audioOnly ? Icons.headphones_rounded : Icons.movie_outlined),
          title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text([
            if (item.quality.isNotEmpty) item.quality,
            if (ready) s.completed else if (live) s.videoOfflineLoading else s.videoOfflinePaused,
            if (progress != null) s.videoOfflineProgress(mib(item.received), mib(item.total)),
            if (item.issue case final issue?) _error(s, issue),
            if (!live && !ready && item.id != _matching?.id) s.videoOfflineResume,
          ].join(' · ')),
          onTap: ready && !_working ? () => _play(item) : null,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (live)
                IconButton(
                  tooltip: s.pause,
                  icon: const Icon(Icons.pause_rounded),
                  onPressed: _working ? null : () =>
                      _act((_) => mediaDownloads.pause(item.id)),
                )
              else if (ready)
                IconButton(
                  tooltip: s.play,
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: _working ? null : () => _play(item),
                ),
              IconButton(
                tooltip: s.remove,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: _working || live ? null : () => _remove(item),
              ),
            ],
          ),
        ),
        if (live) LinearProgressIndicator(value: progress),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final items = _items;
    final current = _matching;
    final canSave = widget.current != null && _issue == null && items != null &&
        (current == null || current.state == FileState.paused ||
            current.state == FileState.failed && current.issue != FileIssue.changed);
    return Scaffold(
      appBar: AppBar(
        title: Text(s.videoOffline),
        actions: [
          if (!_blocked)
            IconButton(
              tooltip: s.refresh,
              onPressed: _working ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _blocked
                ? Padding(padding: const EdgeInsets.all(Space.xl), child: Text(s.videoOfflineBlocked))
                : ListView.builder(
                    padding: const EdgeInsets.all(Space.lg),
                    itemCount: 1 + (items?.length ?? 0),
                    itemBuilder: (context, index) {
                      if (index > 0) return _item(items![index - 1]);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_working || items == null && _issue == null)
                            const LinearProgressIndicator(),
                          if (_issue case final issue?)
                            ListTile(
                              title: Text(_error(s, issue)),
                              trailing: TextButton(onPressed: _refresh, child: Text(s.retry)),
                            ),
                          if (canSave)
                            FilledButton.icon(
                              onPressed: _working ? null : _save,
                              icon: const Icon(Icons.download_rounded),
                              label: Text(current == null ? s.videoSaveOffline : s.resume),
                            )
                          else if (items?.isEmpty == true && _issue == null)
                            Padding(
                              padding: const EdgeInsets.all(Space.xl),
                              child: Text(s.videoOfflineEmpty, textAlign: TextAlign.center),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
