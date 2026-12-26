import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../security/security_controller.dart';
import '../community_services.dart';
import 'community_controls.dart';
import 'generate_artwork.dart';

/// Only one reviewed post can be in flight, even when the profile exposes
/// several entry points. Never queue a second tap behind a network request.
bool _sharingActivity = false;
bool _reviewingPost = false;

// An approval belongs to a single uninterrupted session. Remember even a
// short incognito interval while a prompt or destination lookup is open.
class _PostSession {
  _PostSession(BuildContext context)
    : security = SecurityScope.maybeOf(context),
      reading = ReadingScope.maybeOf(context),
      page = ModalRoute.of(context) {
    session = security?.coverSession;
    security?.addListener(_observe);
    reading?.addListener(_observe);
    _observe();
  }

  final SecurityController? security;
  final ReadingPreferences? reading;
  final ModalRoute<dynamic>? page;
  late final int? session;
  bool expired = false;

  void _observe() {
    if (security?.coverSession != session ||
        security?.sealed == true ||
        reading?.incognito == true) {
      expired = true;
    }
  }

  bool valid(BuildContext context) =>
      context.mounted &&
      !expired &&
      page?.isActive == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
      identical(reading, ReadingScope.maybeOf(context));

  bool current(BuildContext context) =>
      valid(context) && page?.isCurrent == true;

  void dispose() {
    security?.removeListener(_observe);
    reading?.removeListener(_observe);
  }
}

Future<void> shareDiscordActivity(
  BuildContext context, {
  required DiscordSharing sharing,
  required String kind,
  String username = '',
  String title = '',
  String detail = '',
  int number = 0,
  List<String> titles = const [],
}) async {
  if (_sharingActivity || _reviewingPost) return;
  final review = _PostSession(context);
  bool allowed() =>
      review.current(context) &&
      review.security != null &&
      review.reading != null;
  if (!allowed()) {
    review.dispose();
    notify(context, context.l10n.discordRestricted);
    return;
  }
  _sharingActivity = true;
  try {
    if (username.isEmpty) {
      final s = context.l10n;
      final alias = await showInputPrompt(
        context,
        title: s.discordReview,
        action: s.discordActivityPreview,
        fields: [PromptField('discord-alias', s.communityUsername)],
        hint: s.discordActivityAlias,
      );
      if (alias == null || !allowed()) return;
      username = alias.single;
    }
    final message = await prepareDiscordMessage(
      kind: kind,
      username: username,
      title: title,
      detail: detail,
      number: number,
      titles: titles,
    );
    if (!context.mounted || !allowed()) return;
    await shareToDiscord(
      context,
      sharing: sharing,
      kind: 'share',
      image: Uint8List(0),
      title: '',
      text: message,
      alias: username,
    );
  } catch (_) {
    if (context.mounted && allowed()) {
      notify(context, context.l10n.discordActivityInvalid);
    }
  } finally {
    review.dispose();
    _sharingActivity = false;
  }
}

Future<bool> shareToDiscord(
  BuildContext context, {
  required String kind,
  required Uint8List image,
  required String title,
  String author = '',
  String text = '',
  String character = '',
  String model = '',
  String prompt = '',
  String alias = '',
  VoidCallback? onUncertain,
  bool Function()? currentDraft,
  Listenable? draftChanges,
  bool uncertain = false,
  DiscordSharing? sharing,
}) async {
  if (_reviewingPost) return false;
  final repository =
      sharing ??
      AppServicesScope.maybeOf(context)?.community ??
      communityRepository;
  final review = _PostSession(context);
  bool valid() =>
      review.valid(context) &&
      (currentDraft?.call() ?? true) &&
      identical(
        repository,
        sharing ??
            AppServicesScope.maybeOf(context)?.community ??
            communityRepository,
      );
  bool allowed() => valid() && review.page?.isCurrent == true;
  if (repository is! DiscordSharing || !allowed()) {
    review.dispose();
    notify(context, context.l10n.discordRestricted);
    return false;
  }
  var sending = false;
  _reviewingPost = true;
  try {
    final destination = await repository.discordDestination();
    if (!context.mounted || !allowed()) return false;
    var consent = false;
    Widget dialog() => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        if (!valid() || ModalRoute.isCurrentOf(context) != true) {
          consent = false;
          return AlertDialog(
            scrollable: true,
            content: Text(s.discordRestricted),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(s.cancel),
              ),
            ],
          );
        }
        return AlertDialog(
          insetPadding: const EdgeInsets.all(Space.md),
          scrollable: true,
          title: Text(s.discordReview),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (uncertain)
                Text(
                  s.discordUncertain,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              Text(
                kind == 'share' ? s.discordActivityAudience : s.discordAudience,
              ),
              const SizedBox(height: Space.sm),
              SelectableText(
                destination.url,
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: Space.md),
              if (kind != 'share' && alias.isNotEmpty) ...[
                Text(
                  s.communityUsername,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                Text(alias),
                const SizedBox(height: Space.sm),
              ],
              if (kind == 'share')
                SelectableText(text)
              else
                Image.memory(
                  image,
                  semanticLabel: s.artPreview,
                  height: 190,
                  cacheHeight: 420,
                  fit: BoxFit.contain,
                ),
              if (kind == 'character_art') ...[
                const SizedBox(height: Space.sm),
                Text(s.discordArtCaption),
              ],
              for (final (label, value) in [
                (s.communityCharacterName, character),
                (s.bookTitle, title),
                (s.author, author),
                if (kind == 'quote') (s.quoteText, text),
                (s.communityModel, model),
                (s.discordPublicPrompt, prompt),
              ])
                if (kind != 'share' && value.isNotEmpty) ...[
                  const SizedBox(height: Space.md),
                  Text(label, style: Theme.of(context).textTheme.labelLarge),
                  Text(value),
                ],
              if (kind == 'quote' && text.runes.length > 2000)
                Text(s.discordExcerpt),
              if (kind == 'character_art') ...[
                const Divider(),
                if (prompt.isEmpty) Text(s.discordOmittedPrompt),
                Text(s.discordLocalDescription),
              ],
              const Divider(),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(s.discordPublicApproval),
                value: consent,
                onChanged: (value) => update(() => consent = value == true),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: consent
                  ? () {
                      if (valid() && ModalRoute.isCurrentOf(context) == true) {
                        Navigator.pop(context, true);
                      }
                    }
                  : null,
              child: Text(s.discordPost),
            ),
          ],
        );
      },
    );
    final approved = await showDialog<bool>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: Listenable.merge([
          review.security,
          review.reading,
          draftChanges,
        ]),
        builder: (_, _) => dialog(),
      ),
    );
    if (approved != true || !consent || !allowed()) return false;
    final current = await repository.discordDestination();
    if (!context.mounted || !allowed()) return false;
    if (current != destination) {
      notify(context, context.l10n.communityFailure(CommunityIssue.stale));
      return false;
    }
    sending = true;
    await repository.postToDiscord(
      destination: destination,
      kind: kind,
      image: image,
      title: title,
      author: author,
      text: text,
      character: character,
      model: model,
      prompt: prompt,
    );
    if (!context.mounted || !allowed()) return false;
    notify(context, context.l10n.discordSent);
    return true;
  } catch (error) {
    final issue = communityIssue(error);
    final unknown =
        sending &&
        {
          CommunityIssue.partial,
          CommunityIssue.timeout,
          CommunityIssue.stale,
          CommunityIssue.unavailable,
        }.contains(issue);
    if (unknown) onUncertain?.call();
    if (context.mounted && allowed()) {
      notify(
        context,
        unknown
            ? context.l10n.discordUncertain
            : context.l10n.communityFailure(issue),
      );
    }
    return false;
  } finally {
    if (image.isNotEmpty) {
      unawaited(
        ResizeImage.resizeIfNeeded(null, 420, MemoryImage(image)).evict(),
      );
    }
    review.dispose();
    _reviewingPost = false;
  }
}

class DiscordArtPage extends StatefulWidget {
  const DiscordArtPage({
    super.key,
    required this.sharing,
    this.onPosted,
    this.currentDraft,
    this.bookTitle = '',
    this.bookAuthor = '',
  });

  final String bookTitle;
  final String bookAuthor;

  final DiscordSharing sharing;
  final ValueChanged<ArtworkReceipt>? onPosted;
  final bool Function()? currentDraft;

  @override
  State<DiscordArtPage> createState() => _DiscordArtPageState();
}

class _DiscordArtPageState extends State<DiscordArtPage> {
  final _character = TextEditingController();
  final _description = TextEditingController();
  final _promptDraft = TextEditingController();
  final _draftChanges = ValueNotifier<int>(0);
  bool _seededPrompt = false;
  late final _book = TextEditingController(text: widget.bookTitle);
  late final _author = TextEditingController(text: widget.bookAuthor);
  final _preview = GlobalKey();
  Uint8List? _image;
  String _model = '';
  String _prompt = '';
  bool _generate = false;
  bool _includePrompt = false;
  bool _busy = false;
  bool _generating = false;
  bool _uncertain = false;
  bool _restricted = false;
  bool _reviewOpen = false;
  bool _hardHidden = false;
  SecurityController? _owner;
  ReadingPreferences? _reading;
  bool get _blocked => _busy || _generating || _restricted;

  void _privacyChanged() {
    if (!mounted) return;
    final hidden =
        _owner?.session.locked == true || _reading?.incognito == true;
    if (hidden && !_hardHidden) {
      setState(() {
        _hardHidden = true;
        _restricted = true;
        _clearDraft();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (!identical(_owner, security) || !identical(_reading, reading)) {
      if (_owner != null || _reading != null) _clearDraft();
      _owner?.removeListener(_privacyChanged);
      _reading?.removeListener(_privacyChanged);
      _owner = security;
      _reading = reading;
      _owner?.addListener(_privacyChanged);
      _reading?.addListener(_privacyChanged);
    }
    _restricted = security?.sealed == true || reading?.incognito == true;
    if (_restricted) _generating = false;
    // A native picker may temporarily obscure the app. Conceal the editor
    // during that pause and discard the draft on an actual lock or privacy change.
    final hidden =
        security?.session.locked == true || reading?.incognito == true;
    if (hidden && !_hardHidden) _clearDraft();
    _hardHidden = hidden;
  }

  @override
  void didUpdateWidget(DiscordArtPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.sharing, oldWidget.sharing) ||
        widget.bookTitle != oldWidget.bookTitle ||
        widget.bookAuthor != oldWidget.bookAuthor) {
      _clearDraft();
    }
  }

  int _draft = 0;

  void _dropImage() {
    final old = _image;
    _image = null;
    _model = _prompt = '';
    _includePrompt = false;
    if (old != null) {
      unawaited(
        ResizeImage.resizeIfNeeded(null, 640, MemoryImage(old)).evict(),
      );
    }
  }

  void _clearDraft() {
    _draft++;
    if (_reviewOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _draftChanges.value = _draft;
      });
    }
    _character.clear();
    _description.clear();
    _book.clear();
    _author.clear();
    _promptDraft.clear();
    _seededPrompt = false;
    _dropImage();
    _generate = _generating = false;
    _busy = _reviewOpen = false;
    _uncertain = false;
  }

  bool _current(int draft) =>
      mounted &&
      draft == _draft &&
      !_restricted &&
      (widget.currentDraft?.call() ?? true) &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void dispose() {
    _owner?.removeListener(_privacyChanged);
    _reading?.removeListener(_privacyChanged);
    _dropImage();
    _draftChanges.dispose();
    _promptDraft.dispose();
    _character.dispose();
    _description.dispose();
    _book.dispose();
    _author.dispose();
    super.dispose();
  }

  void _use(Uint8List bytes, {String model = '', String prompt = ''}) {
    setState(() {
      _dropImage();
      _image = bytes;
      _model = model;
      _prompt = prompt;
      _includePrompt = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_image, bytes) || !_current(_draft)) return;
      final target = _preview.currentContext;
      if (target != null) Scrollable.ensureVisible(target);
    });
  }

  Future<void> _select() async {
    if (_blocked || !_current(_draft)) return;
    final draft = _draft;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final image = await widget.sharing.pickArtwork();
      if (image != null && _current(draft)) _use(image);
    } catch (error) {
      if (mounted && _current(draft)) {
        notify(context, communityErrorText(context.l10n, error));
      }
    } finally {
      if (mounted && draft == _draft) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final draft = _draft;
    final bytes = _image;
    if (bytes == null || _blocked || !_current(draft)) return;
    setState(() => _busy = true);
    try {
      final saved = await widget.sharing.saveArtwork(bytes);
      if (mounted && _current(draft) && saved) {
        notify(context, context.l10n.artSaved);
      }
    } catch (_) {
      if (mounted && _current(draft)) {
        notify(context, context.l10n.artSaveFailed);
      }
    } finally {
      if (mounted && draft == _draft) setState(() => _busy = false);
    }
  }

  Future<void> _post() async {
    final draft = _draft;
    final image = _image;
    if (image == null || _blocked || !_current(draft)) return;
    final prompt = _includePrompt ? _prompt : '';
    final receipt = (
      character: _character.text.trim(),
      title: _book.text.trim(),
      author: _author.text.trim(),
      description: _description.text.trim(),
      model: _model,
    );
    if (receipt.character.isEmpty || receipt.title.isEmpty) {
      notify(context, context.l10n.communityBadCharacter);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _busy = _reviewOpen = true);
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final posted = await shareToDiscord(
      context,
      sharing: widget.sharing,
      kind: 'character_art',
      image: image,
      title: receipt.title,
      author: receipt.author,
      character: receipt.character,
      model: receipt.model,
      prompt: prompt,
      draftChanges: _draftChanges,
      uncertain: _uncertain,
      currentDraft: () =>
          mounted &&
          draft == _draft &&
          !_restricted &&
          identical(image, _image) &&
          receipt.character == _character.text.trim() &&
          receipt.title == _book.text.trim() &&
          receipt.author == _author.text.trim() &&
          receipt.description == _description.text.trim() &&
          receipt.model == _model &&
          prompt == (_includePrompt ? _prompt : '') &&
          (widget.currentDraft?.call() ?? true),
      onUncertain: () {
        if (mounted && draft == _draft) setState(() => _uncertain = true);
      },
    );
    if (!mounted || draft != _draft) return;
    setState(() => _busy = _reviewOpen = false);
    if (posted &&
        _current(draft) &&
        route?.isCurrent == true &&
        security?.coverSession == session &&
        security?.sealed != true) {
      widget.onPosted?.call(receipt);
      Navigator.pop(context);
    }
  }

  Widget _group(IconData icon, String title, List<Widget> children) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: theme.colorScheme.primary),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            for (final child in children) ...[
              const SizedBox(height: Space.md),
              child,
            ],
          ],
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label,
    int max, {
    int lines = 1,
  }) => TextField(
    enabled: !_blocked,
    enableIMEPersonalizedLearning: false,
    controller: controller,
    maxLength: max,
    minLines: lines,
    maxLines: lines,
    textInputAction: lines == 1
        ? TextInputAction.next
        : TextInputAction.newline,
    decoration: InputDecoration(labelText: label, counterText: ''),
  );

  Widget _pick(AppStrings s, ThemeData theme) {
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant, width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _blocked ? null : _select,
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.add_photo_alternate_outlined,
                size: 60,
                color: colors.primary,
              ),
              const SizedBox(height: Space.sm),
              Text(
                s.artModelsPick,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              Text(
                s.artModelsFormats,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final draft = _draft;
    if (_restricted) {
      return Scaffold(
        appBar: AppBar(title: Text(s.discordArt)),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Text(s.discordRestricted),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Icon(Icons.auto_awesome, color: theme.colorScheme.primary),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.artModelsUpload,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    s.artModelsSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            // The preview and editor share a short form. Keep both mounted
            // when the user scrolls to the top to inspect a generated image.
            child: Visibility(
              visible: !_reviewOpen,
              maintainState: true,
              replacement: const Center(child: CircularProgressIndicator()),
              child: SingleChildScrollView(
                padding: Space.sheet,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          icon: const Icon(Icons.folder_outlined),
                          label: Text(s.discordPick),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: const Icon(Icons.auto_awesome),
                          label: Text(s.artModelsAi),
                        ),
                      ],
                      selected: {_generate},
                      showSelectedIcon: false,
                      onSelectionChanged: _blocked
                          ? null
                          : (v) => setState(() {
                              _generate = v.single;
                              if (_generate && !_seededPrompt) {
                                _promptDraft.text = _description.text;
                                _seededPrompt = true;
                              }
                            }),
                    ),
                    const SizedBox(height: Space.lg),
                    if (_busy) const LinearProgressIndicator(),
                    if (_image case final bytes?) ...[
                      Image.memory(
                        bytes,
                        key: _preview,
                        fit: BoxFit.contain,
                        height: 280,
                        cacheHeight: 640,
                        semanticLabel: s.artPreview,
                      ),
                      if (_model.isNotEmpty)
                        Text(_model, textAlign: TextAlign.center),
                      if (_prompt.isNotEmpty && _prompt.length <= 500)
                        SwitchListTile(
                          value: _includePrompt,
                          title: Text(s.discordPrompt),
                          subtitle: Text(
                            _includePrompt ? _prompt : s.discordOmittedPrompt,
                          ),
                          onChanged: _blocked
                              ? null
                              : (v) => setState(() => _includePrompt = v),
                        ),
                      OverflowBar(
                        alignment: MainAxisAlignment.center,
                        children: [
                          if (!_generate)
                            TextButton(
                              onPressed: _blocked ? null : _select,
                              child: Text(s.discordPick),
                            ),
                          TextButton(
                            onPressed: _blocked ? null : _save,
                            child: Text(s.save),
                          ),
                          TextButton(
                            onPressed: _blocked
                                ? null
                                : () => setState(_dropImage),
                            child: Text(s.remove),
                          ),
                        ],
                      ),
                    ] else if (!_generate)
                      _pick(s, theme),
                    const SizedBox(height: Space.lg),
                    _group(Icons.person, s.artModelsCharacter, [
                      _field(_character, s.communityCharacterName, 256),
                      _field(
                        _description,
                        s.artModelsDescription,
                        1200,
                        lines: 2,
                      ),
                    ]),
                    const SizedBox(height: Space.lg),
                    _group(Icons.menu_book_rounded, s.bookInfo, [
                      _field(_book, s.bookTitle, 512),
                      _field(_author, s.author, 256),
                    ]),
                    if (_generate) ...[
                      const SizedBox(height: Space.lg),
                      AbsorbPointer(
                        absorbing: _busy,
                        child: ArtworkComposer(
                          key: const ValueKey('character-generator'),
                          character: _character,
                          book: _book,
                          promptController: _promptDraft,
                          onBusy: (busy) {
                            if (mounted && draft == _draft) {
                              setState(() => _generating = busy);
                            }
                          },
                          onResult: (result) {
                            if (!_current(draft)) return;
                            _use(
                              result.bytes,
                              model: result.model,
                              prompt: result.prompt,
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: Space.lg),
                    if (_uncertain)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          s.discordUncertain,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    FilledButton.icon(
                      onPressed: _blocked || _image == null ? null : _post,
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: Text(s.discordReview),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
