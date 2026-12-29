import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/text_share.dart';
import '../../security/security_controller.dart';
import '../community_services.dart';
import 'community_controls.dart';

/// Cover system Back, the app bar and swipe-back with the same refresh result.
Future<bool> showArtDetail(
  BuildContext context, {
  required CommunityRepository repository,
  required CharacterArtItem art,
  Future<Uint8List?>? thumbnail,
}) async {
  if (art.status != ModerationStatus.approved ||
      art.id.isEmpty ||
      ModalRoute.isCurrentOf(context) != true ||
      ReadingScope.maybeOf(context)?.incognito == true ||
      SecurityScope.maybeOf(context)?.sealed == true) {
    return false;
  }
  var changed = false;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _ArtDetail(
        art: art,
        thumbnail: thumbnail,
        repository: repository,
        likesChanged: () => changed = true,
      ),
    ),
  );
  return changed;
}

class _ArtDetail extends StatefulWidget {
  const _ArtDetail({
    required this.repository,
    required this.art,
    required this.thumbnail,
    required this.likesChanged,
  });

  final CommunityRepository repository;
  final CharacterArtItem art;
  final Future<Uint8List?>? thumbnail;
  final VoidCallback likesChanged;

  @override
  State<_ArtDetail> createState() => _ArtDetailState();
}

class _ArtDetailState extends State<_ArtDetail> {
  late bool _liked = widget.art.likedByMe;
  bool _liking = false;
  bool _reported = false;
  bool _saving = false;
  bool _loading = false;
  bool _detail = false;
  String? _approvedDetailUrl;
  Uint8List? _image;
  SecurityController? _security;
  int? _session;
  int? _artRevision;
  int _revision = 0;
  bool _started = false;
  bool _private = false;
  ModalRoute<dynamic>? _dialog;

  String get _url => widget.art.imageUrl.isEmpty
      ? widget.art.thumbnailUrl
      : widget.art.imageUrl;
  String get _host => Uri.tryParse(_url)?.host ?? '';

  bool _current(int revision) =>
      mounted &&
      !_private &&
      _revision == revision &&
      _security?.sealed != true &&
      _session == _security?.coverSession &&
      _artRevision == _security?.artRevision;

  bool _visible(int revision) =>
      _current(revision) &&
      ModalRoute.isCurrentOf(context) == true &&
      TickerMode.valuesOf(context).enabled;

  bool _reviewing(int revision) =>
      _current(revision) && _dialog?.isCurrent == true;

  void _dismissDialog() {
    final dialog = _dialog;
    _dialog = null;
    if (dialog == null) return;
    scheduleMicrotask(() {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final private = ReadingScope.maybeOf(context)?.incognito == true;
    if (private != _private ||
        !identical(_security, security) ||
        security?.coverSession != _session ||
        security?.artRevision != _artRevision ||
        security?.sealed == true) {
      _private = private;
      _security = security;
      _session = security?.coverSession;
      _artRevision = security?.artRevision;
      _revision++;
      _approvedDetailUrl = null;
      _dismissDialog();
      _loading = false;
      _replace(null, private: true);
    }
    if (!_started) {
      _started = true;
      final revision = _revision;
      // Only a distinct gallery thumbnail may appear before consent.
      final thumb = widget.art.thumbnailUrl;
      if (thumb.isNotEmpty &&
          thumb != widget.art.imageUrl &&
          security?.hideArtwork != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_current(revision)) _load();
        });
      }
    }
  }

  void _replace(Uint8List? image, {bool detail = false, bool private = false}) {
    final old = _image;
    // The gallery owns its supplied thumbnail and reuses the same MemoryImage
    // when this page closes. Only purge it here on a privacy transition.
    final evict = private || _detail || widget.thumbnail == null;
    _detail = detail;
    _image = image;
    if (evict && old != null && !identical(old, image)) {
      unawaited(MemoryImage(old).evict());
    }
  }

  @override
  void dispose() {
    _dismissDialog();
    _replace(null);
    super.dispose();
  }

  Future<void> _load({CharacterArtDetails? details}) async {
    final revision = _revision;
    if (_loading ||
        _detail ||
        !_visible(revision) ||
        _security?.hideArtwork == true) {
      return;
    }
    if (details != null) {
      if (_host.isEmpty || _dialog != null) return;
      final url = _url;
      if (_approvedDetailUrl != url) {
        final s = context.l10n;
        final approved = await confirmReaderAction(
          context,
          s.artDetailLoad,
          s.artDetailApproval(_host),
          action: s.artDetailLoad,
          onRoute: (route) => _dialog = route,
        );
        if (_revision == revision) _dialog = null;
        if (!approved ||
            !_visible(revision) ||
            _security?.hideArtwork == true ||
            url != _url) {
          return;
        }
        // A retry of this image in the same privacy session needs no new prompt.
        _approvedDetailUrl = url;
      }
    }
    setState(() => _loading = true);
    try {
      final image = details != null
          ? await details.artDetail(widget.art.id, _url, approved: true)
          : widget.thumbnail != null
          ? await widget.thumbnail
          : await widget.repository.artwork(widget.art.id);
      if (!mounted || !_visible(revision) || _security?.hideArtwork == true) {
        return;
      }
      if (image == null || image.isEmpty) {
        notify(context, context.l10n.communityArtUnavailable);
        return;
      }
      _replace(image, detail: details != null);
    } catch (error) {
      if (mounted && _visible(revision) && details != null) {
        notify(context, communityErrorText(context.l10n, error));
      }
    } finally {
      if (_current(revision)) setState(() => _loading = false);
    }
  }

  Future<void> _save(DiscordSharing saver) async {
    final revision = _revision;
    final image = _image;
    if (!_visible(revision) ||
        _saving ||
        !_detail ||
        image == null ||
        _security?.hideArtwork == true) {
      return;
    }
    setState(() => _saving = true);
    try {
      final saved = await saver.saveArtwork(image);
      if (mounted && saved && _visible(revision)) {
        notify(context, context.l10n.artSaved);
      }
    } catch (_) {
      if (mounted && _visible(revision)) {
        notify(context, context.l10n.artSaveFailed);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _like() async {
    final revision = _revision;
    if (_liking || !_visible(revision)) return;
    setState(() => _liking = true);
    try {
      final liked = await widget.repository.toggleCharacterArtLike(
        widget.art.id,
      );
      if (!_current(revision)) return;
      _liked = liked;
      widget.likesChanged();
    } catch (error) {
      if (mounted && _visible(revision)) {
        notify(context, communityErrorText(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _liking = false);
    }
  }

  Future<void> _report(CharacterArtDetails details) async {
    final revision = _revision;
    if (_reported || !_visible(revision)) return;
    final sent = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        _dialog = ModalRoute.of(dialog);
        return _ReportArt(
          character: widget.art.characterName,
          submit: (reason) {
            if (!_reviewing(revision)) {
              throw const CommunityBackendException(
                CommunityIssue.stale,
                operation: 'report_art',
              );
            }
            return details.reportArt(widget.art.id, reason, approved: true);
          },
        );
      },
    );
    _dialog = null;
    if (mounted && sent == true && _current(revision)) {
      setState(() => _reported = true);
      if (_visible(revision)) notify(context, context.l10n.artDetailReported);
    }
  }

  Future<void> _share() async {
    final revision = _revision;
    if (!_visible(revision)) return;
    final art = widget.art;
    final s = context.l10n;
    // The device handoff includes only visible public attribution. A remote
    // image URL may be signed. Keep it and the generation prompt private.
    final text = [
      art.characterName,
      art.bookTitle,
      if (art.submitterUsername.isNotEmpty)
        s.communityByArtist(art.submitterUsername),
    ].join('\n');
    final share = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        _dialog = ModalRoute.of(dialog);
        void choose(bool? value) {
          if (_reviewing(revision)) Navigator.pop(dialog, value);
        }

        return AlertDialog(
          title: Text(s.artDetailShare),
          content: SelectableText(text),
          scrollable: true,
          actions: [
            TextButton(onPressed: () => choose(null), child: Text(s.cancel)),
            TextButton.icon(
              icon: const Icon(Icons.copy_rounded),
              label: Text(s.copy),
              onPressed: () => choose(false),
            ),
            if (canShareText)
              FilledButton.icon(
                icon: const Icon(Icons.share_outlined),
                label: Text(s.share),
                onPressed: () => choose(true),
              ),
          ],
        );
      },
    );
    _dialog = null;
    if (!mounted || share == null || !_visible(revision)) return;
    if (!share) {
      await copyText(context, text);
      return;
    }
    final result = await shareText(text);
    if (mounted &&
        _visible(revision) &&
        result == TextShareResult.unavailable) {
      notify(context, context.l10n.statsShareUnavailable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final Object service = widget.repository;
    final approved = _current(_revision);
    final showArtwork = approved && _security?.hideArtwork != true;
    final image = showArtwork && TickerMode.valuesOf(context).enabled
        ? _image
        : null;
    final art = widget.art;
    final likeCount =
        art.likesCount + (_liked ? 1 : 0) - (art.likedByMe ? 1 : 0);
    return PopScope(
      canPop: !_liking,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            approved ? art.characterName : s.artGalleryDetail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (approved)
              IconButton(
                tooltip: s.artDetailShare,
                onPressed: _share,
                icon: const Icon(Icons.share_outlined),
              ),
            if (approved && service is CharacterArtDetails && !_reported)
              IconButton(
                tooltip: s.artDetailReport,
                onPressed: () => _report(service),
                icon: const Icon(Icons.flag_outlined),
              ),
          ],
        ),
        body: !approved
            ? const SizedBox.shrink()
            : SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final artwork = ColoredBox(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (image != null)
                            _ArtZoom(
                              key: ObjectKey(image),
                              bytes: image,
                              label: s.communityArtImage(art.characterName),
                            )
                          else if (!_loading)
                            Center(
                              child: Icon(
                                Icons.image_outlined,
                                size: Space.target,
                                semanticLabel: s.communityArtUnavailable,
                              ),
                            ),
                          if (_loading)
                            const Center(child: CircularProgressIndicator()),
                        ],
                      ),
                    );
                    final information = Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: Space.sm,
                            runSpacing: Space.sm,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (showArtwork &&
                                  !_detail &&
                                  _host.isNotEmpty &&
                                  service is CharacterArtDetails)
                                FilledButton.icon(
                                  onPressed: _loading
                                      ? null
                                      : () => _load(details: service),
                                  icon: const Icon(Icons.image_outlined),
                                  label: Text(s.artDetailLoad),
                                )
                              else if (showArtwork &&
                                  _detail &&
                                  service is DiscordSharing)
                                FilledButton.icon(
                                  onPressed: _saving
                                      ? null
                                      : () => _save(service),
                                  icon: const Icon(Icons.save_alt_outlined),
                                  label: Text(s.artDetailSave),
                                ),
                              Tooltip(
                                message: _liked
                                    ? s.communityUnlike
                                    : s.communityLike,
                                child: FilledButton.tonalIcon(
                                  onPressed: _liking ? null : _like,
                                  icon: Icon(
                                    _liked
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border,
                                    color: _liked
                                        ? Theme.of(context).colorScheme.error
                                        : null,
                                  ),
                                  label: Text(
                                    s.formatNumber(
                                      likeCount < 0 ? 0 : likeCount,
                                    ),
                                  ),
                                ),
                              ),
                              if (_reported)
                                Chip(label: Text(s.artDetailReported)),
                            ],
                          ),
                          const SizedBox(height: Space.lg),
                          _ArtInformation(art: art),
                        ],
                      ),
                    );
                    if (!showArtwork) {
                      return SingleChildScrollView(child: information);
                    }
                    if (box.maxWidth >= Space.rail) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 3, child: artwork),
                          Expanded(
                            flex: 2,
                            child: SingleChildScrollView(child: information),
                          ),
                        ],
                      );
                    }
                    return SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AspectRatio(aspectRatio: 1, child: artwork),
                          information,
                        ],
                      ),
                    );
                  },
                ),
              ),
      ),
    );
  }
}

class _ArtInformation extends StatelessWidget {
  const _ArtInformation({required this.art});
  final CharacterArtItem art;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final artist = art.submitterUsername.trim();
    final submitted = art.submittedAtMs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(art.characterName, style: type.headlineSmall),
        Text(art.bookTitle, style: type.titleMedium),
        if (art.bookAuthor.isNotEmpty)
          Text(s.communityByArtist(art.bookAuthor)),
        if (art.isFeatured)
          Chip(
            avatar: const Icon(Icons.star_rounded),
            label: Text(s.artDetailFeatured),
          ),
        if (art.description.isNotEmpty) ...[
          const SizedBox(height: Space.lg),
          Text(s.description, style: type.titleSmall),
          SelectableText(art.description),
        ],
        if (art.aiModel.isNotEmpty || art.prompt.isNotEmpty) ...[
          const SizedBox(height: Space.lg),
          Text(s.artDetailGeneration, style: type.titleSmall),
          if (art.aiModel.isNotEmpty) Text(art.aiModel),
          if (art.prompt.isNotEmpty) SelectableText(art.prompt),
        ],
        if (art.tags.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final tag in art.tags)
                Chip(label: Text(tag, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ],
        const SizedBox(height: Space.lg),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(
            child: artist.isEmpty
                ? const Icon(Icons.person_outline_rounded)
                : Text(artist.characters.first.toUpperCase()),
          ),
          title: Text(artist.isEmpty ? s.artDetailAnonymous : artist),
          subtitle: submitted > 0 && submitted <= 8640000000000000
              ? Text(
                  MaterialLocalizations.of(context).formatMediumDate(
                    DateTime.fromMillisecondsSinceEpoch(submitted),
                  ),
                )
              : null,
        ),
      ],
    );
  }
}

class _ArtZoom extends StatefulWidget {
  const _ArtZoom({super.key, required this.bytes, required this.label});
  final Uint8List bytes;
  final String label;

  @override
  State<_ArtZoom> createState() => _ArtZoomState();
}

class _ArtZoomState extends State<_ArtZoom> {
  final _transform = TransformationController();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  // Buttons preserve the image point at the center and keep the same bounds
  // as pinch zoom. The matrix and gestures stay entirely in Flutter.
  void _zoom(double scale, Size size) {
    final next = scale.clamp(1.0, 4.0).toDouble();
    final center = size.center(Offset.zero);
    final scene = _transform.toScene(center);
    double offset(double center, double point, double extent) =>
        (center - point * next).clamp(extent * (1 - next), 0.0).toDouble();
    _transform.value = Matrix4.diagonal3Values(next, next, 1)
      ..setTranslationRaw(
        offset(center.dx, scene.dx, size.width),
        offset(center.dy, scene.dy, size.height),
        0,
      );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return LayoutBuilder(
      builder: (context, box) => Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(
            transformationController: _transform,
            minScale: 1,
            maxScale: 4,
            child: Image.memory(
              widget.bytes,
              semanticLabel: widget.label,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  Center(child: Text(s.communityArtUnavailable)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(Space.sm),
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: Space.pill,
                child: ValueListenableBuilder(
                  valueListenable: _transform,
                  builder: (_, matrix, _) {
                    final scale = matrix.getMaxScaleOnAxis();
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: s.artDetailZoomOut,
                          onPressed: scale <= 1
                              ? null
                              : () => _zoom(scale / 1.5, box.biggest),
                          icon: const Icon(Icons.zoom_out_rounded),
                        ),
                        Flexible(
                          child: Tooltip(
                            message: s.artDetailResetZoom,
                            child: TextButton(
                              onPressed: scale <= 1
                                  ? null
                                  : () => _zoom(1, box.biggest),
                              child: Text(
                                s.artDetailZoomPercent(
                                  s.formatNumber((scale * 100).round()),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: s.artDetailZoomIn,
                          onPressed: scale >= 4
                              ? null
                              : () => _zoom(scale * 1.5, box.biggest),
                          icon: const Icon(Icons.zoom_in_rounded),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReportArt extends StatefulWidget {
  const _ReportArt({required this.character, required this.submit});
  final String character;
  final Future<void> Function(String) submit;

  @override
  State<_ReportArt> createState() => _ReportArtState();
}

class _ReportArtState extends State<_ReportArt> {
  int? _choice;
  String _custom = '';
  bool _sending = false;
  CommunityIssue? _error;

  Future<void> _submit(String reason) async {
    final route = ModalRoute.of(context);
    if (_sending || reason.isEmpty || route == null || !route.isCurrent) return;
    setState(() {
      _error = null;
      _sending = true;
    });
    try {
      await widget.submit(reason);
      if (!mounted || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.pop(context, true);
      } else {
        route.navigator?.removeRoute(route, true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = communityIssue(error);
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final reasons = [
      s.artDetailNotAi,
      s.artDetailInappropriate,
      s.artDetailWrongBook,
      s.artDetailCopyright,
      s.artDetailSpam,
      s.artDetailOther,
    ];
    final choice = _choice;
    final other = choice == reasons.length - 1;
    final reason = choice == null
        ? ''
        : other
        ? _custom.trim()
        : reasons[choice];
    return PopScope(
      canPop: !_sending,
      child: AlertDialog(
        title: Text(s.artDetailReport),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.artDetailReportHint(widget.character)),
            RadioGroup<int>(
              groupValue: choice,
              onChanged: (value) {
                if (!_sending) setState(() => _choice = value);
              },
              child: Column(
                children: [
                  for (final (index, label) in reasons.indexed)
                    RadioListTile<int>(
                      title: Text(label),
                      value: index,
                      contentPadding: EdgeInsets.zero,
                      enabled: !_sending,
                    ),
                ],
              ),
            ),
            if (other)
              TextFormField(
                initialValue: _custom,
                decoration: InputDecoration(labelText: s.artDetailReason),
                maxLines: 3,
                maxLength: 512,
                readOnly: _sending,
                onChanged: (text) => setState(() => _custom = text),
              ),
            if (_error case final issue?)
              Semantics(
                liveRegion: true,
                child: Text(
                  s.communityFailure(issue),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _sending ? null : () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: reason.isEmpty || _sending
                ? null
                : () => _submit(reason),
            child: Text(_sending ? s.loading : s.artDetailSendReport),
          ),
        ],
      ),
    );
  }
}
