import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../community_services.dart';
import 'community_controls.dart';
import 'generate_artwork.dart';

/// Only one reviewed post can be in flight, even when the profile exposes
/// several entry points. Never queue a second tap behind a network request.
bool _sharingActivity = false;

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
  if (_sharingActivity) return;
  final security = SecurityScope.maybeOf(context);
  final settings = ReadingScope.maybeOf(context);
  final route = ModalRoute.of(context);
  final session = security?.coverSession;
  bool allowed() =>
      context.mounted &&
      route?.isCurrent == true &&
      security?.coverSession == session &&
      security?.sealed == false &&
      settings?.incognito == false;
  if (!allowed()) {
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
    );
  } catch (_) {
    if (context.mounted && allowed()) {
      notify(context, context.l10n.discordActivityInvalid);
    }
  } finally {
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
  DiscordSharing? sharing,
}) async {
  final repository =
      sharing ??
      AppServicesScope.maybeOf(context)?.community ??
      communityRepository;
  final security = SecurityScope.maybeOf(context);
  final settings = ReadingScope.maybeOf(context);
  final route = ModalRoute.of(context);
  final session = security?.coverSession;
  bool allowed() =>
      context.mounted &&
      route?.isCurrent == true &&
      security?.coverSession == session &&
      security?.sealed != true &&
      settings?.incognito != true;
  if (repository is! DiscordSharing || !allowed()) {
    notify(context, context.l10n.discordRestricted);
    return false;
  }
  var sending = false;
  try {
    final destination = await repository.discordDestination();
    if (!context.mounted || !allowed()) return false;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) {
        final s = context.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(s.discordReview),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
              if (kind == 'share')
                SelectableText(text)
              else
                Image.memory(
                  image,
                  height: 190,
                  cacheHeight: 420,
                  fit: BoxFit.contain,
                ),
              for (final value in [
                character,
                title,
                author,
                text,
                model,
                prompt,
              ])
                if (kind != 'share' && value.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.sm),
                    child: Text(value),
                  ),
              if (text.characters.length > 2000) Text(s.discordExcerpt),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.discordPost),
            ),
          ],
        );
      },
    );
    if (approved != true || !allowed()) return false;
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
    if (context.mounted && allowed()) notify(context, context.l10n.discordSent);
    return true;
  } catch (error) {
    if (context.mounted && allowed()) {
      final issue = communityIssue(error);
      notify(
        context,
        sending &&
                {
                  CommunityIssue.partial,
                  CommunityIssue.timeout,
                  CommunityIssue.stale,
                  CommunityIssue.unavailable,
                }.contains(issue)
            ? context.l10n.discordUncertain
            : context.l10n.communityFailure(issue),
      );
    }
    return false;
  }
}

class DiscordArtPage extends StatefulWidget {
  const DiscordArtPage({
    super.key,
    required this.sharing,
    this.onPosted,
    this.bookTitle = '',
    this.bookAuthor = '',
  });

  final String bookTitle;
  final String bookAuthor;

  final DiscordSharing sharing;
  final ValueChanged<ArtworkReceipt>? onPosted;

  @override
  State<DiscordArtPage> createState() => _DiscordArtPageState();
}

class _DiscordArtPageState extends State<DiscordArtPage> {
  final _character = TextEditingController();
  final _description = TextEditingController();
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
  bool get _blocked => _busy || _generating;

  @override
  void dispose() {
    _character.dispose();
    _description.dispose();
    _book.dispose();
    _author.dispose();
    super.dispose();
  }

  void _use(Uint8List bytes, {String model = '', String prompt = ''}) {
    setState(() {
      _image = bytes;
      _model = model;
      _prompt = prompt;
      _includePrompt = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _preview.currentContext;
      if (target != null) Scrollable.ensureVisible(target);
    });
  }

  Future<void> _select() async {
    if (_blocked) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final image = await widget.sharing.pickArtwork();
      if (mounted && image != null) _use(image);
    } catch (error) {
      if (mounted) notify(context, communityErrorText(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final bytes = _image;
    if (bytes == null || _blocked) return;
    setState(() => _busy = true);
    try {
      final saved = await widget.sharing.saveArtwork(bytes);
      if (mounted && saved) notify(context, context.l10n.artSaved);
    } catch (_) {
      if (mounted) notify(context, context.l10n.artSaveFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _post() async {
    final image = _image;
    if (image == null || _blocked) return;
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
    setState(() => _busy = true);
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
      prompt: _includePrompt ? _prompt : '',
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (posted &&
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
            child: SingleChildScrollView(
              padding: Space.sheet,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                        : (v) => setState(() => _generate = v.single),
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
                        subtitle: _includePrompt ? Text(_prompt) : null,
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
                              : () => setState(() {
                                  _image = null;
                                  _prompt = _model = '';
                                  _includePrompt = false;
                                }),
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
                        initialPrompt: _description.text,
                        onBusy: (busy) => setState(() => _generating = busy),
                        onResult: (result) => _use(
                          result.bytes,
                          model: result.model,
                          prompt: result.prompt,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: Space.lg),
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
    );
  }
}
