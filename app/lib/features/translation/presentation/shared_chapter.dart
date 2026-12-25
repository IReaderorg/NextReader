import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/shared_translation.dart';
import 'shared_settings.dart';

typedef SharedChoice = ({bool provider, String? text});

Future<SharedChoice?> openSharedChapter(
  BuildContext context, {
  required SharedTranslations repository,
  required int bookId,
  required int chapterIndex,
  required String language,
  bool offerProvider = false,
}) async {
  final reading = ReadingScope.maybeOf(context);
  final security = SecurityScope.maybeOf(context);
  if (reading?.incognito == true || security?.sealed == true) return null;
  final options = reading?.sharedTranslation ?? const SharingOptions();
  return Navigator.of(context).push<SharedChoice>(
    MaterialPageRoute(
      builder: (_) => _SharedChapterPage(
        repository: repository,
        bookId: bookId,
        chapterIndex: chapterIndex,
        options: options,
        language: options.language.isEmpty ? language : options.language,
        offerProvider: offerProvider,
      ),
    ),
  );
}

class _SharedChapterPage extends StatefulWidget {
  const _SharedChapterPage({
    required this.repository,
    required this.bookId,
    required this.chapterIndex,
    required this.options,
    required this.language,
    required this.offerProvider,
  });

  final SharedTranslations repository;
  final int bookId;
  final int chapterIndex;
  final SharingOptions options;
  final String language;
  final bool offerProvider;

  @override
  State<_SharedChapterPage> createState() => _SharedChapterPageState();
}

class _SharedChapterPageState extends State<_SharedChapterPage> {
  late Future<SharedChapter> _chapter = widget.repository.prepare(
    widget.bookId,
    widget.chapterIndex,
  );
  late final _language = TextEditingController(text: widget.language);
  List<SharedEdition>? _matches;
  SharedEdition? _preview;
  String? _searched;
  bool _busy = false;
  bool _published = false;
  bool _ambiguous = false;
  Object? _issue;

  @override
  void dispose() {
    _language.dispose();
    super.dispose();
  }

  Future<void> _act(
    SharedChapter chapter,
    SharingAction action, [
    SharedEdition? edition,
  ]) async {
    if (_busy) return;
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        security?.sealed != true &&
        security?.coverSession == session &&
        (!(chapter.mature || chapter.unclassified) ||
            (security?.session.adultLocked != true &&
                widget.options.showMature &&
                reading?.sharedTranslation.showMature == true)) &&
        reading?.incognito != true &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!current()) return;
    final share = action == SharingAction.share;
    final target = share
        ? chapter.savedLanguage
        : edition?.to ?? _language.text.trim();
    if (target == null || target.isEmpty) {
      notify(context, s.sharingInvalid);
      return;
    }
    final approve = switch (action) {
      SharingAction.share => s.sharingPublish,
      SharingAction.lookup => s.sharingFind,
      SharingAction.download => s.sharingPreview,
      SharingAction.save => s.sharingSave,
    };
    final detail = switch (action) {
      SharingAction.share => [
        s.sharingPublic(chapter.endpoint),
        chapter.title,
        chapter.author,
        chapter.chapter,
        target,
        widget.options.contributor,
        if (chapter.mature || chapter.unclassified) s.sharingNoModeration,
      ].where((part) => part.isNotEmpty).join('\n'),
      SharingAction.lookup => s.sharingLookupHint(chapter.endpoint, target),
      SharingAction.download => s.sharingDownloadHint(chapter.endpoint),
      SharingAction.save => s.sharingSaveHint(chapter.endpoint),
    };
    FocusScope.of(context).unfocus();
    if (!await confirmReaderAction(context, approve, detail, action: approve) ||
        !current()) {
      return;
    }
    setState(() {
      _issue = null;
      _busy = true;
    });
    try {
      final rows = await widget.repository.run(
        chapter,
        action: action,
        target: target,
        options: widget.options,
        edition: edition,
      );
      if (!mounted || !current()) return;
      switch (action) {
        case SharingAction.lookup:
          setState(() {
            _matches = rows;
            _searched = target;
            _preview = null;
          });
        case SharingAction.download:
          if (rows.length != 1 || rows.single.text.isEmpty) {
            throw const SharingFailure(SharingIssue.invalid);
          }
          setState(() => _preview = rows.single);
        case SharingAction.save:
          notify(context, s.sharingSaved);
          Navigator.pop(context, (provider: false, text: edition?.text));
        case SharingAction.share:
          setState(() => _published = true);
          notify(context, s.sharingPublished);
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _issue = error;
          if (share &&
              error is SharingFailure &&
              (error.issue == SharingIssue.partial ||
                  error.issue == SharingIssue.unavailable)) {
            _ambiguous = true;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final locked =
        SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    return Scaffold(
      appBar: AppBar(title: Text(s.sharingTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: locked
                ? Center(child: Text(s.catalogTextPrivacy))
                : FutureBuilder(
                    future: _chapter,
                    builder: (context, result) {
                      final chapter = result.data;
                      return ListView(
                        padding: const EdgeInsets.all(Space.page),
                        children: [
                          if (widget.offerProvider) ...[
                            FilledButton.tonalIcon(
                              onPressed: _busy
                                  ? null
                                  : () => Navigator.pop(context, (
                                      provider: true,
                                      text: null as String?,
                                    )),
                              icon: const Icon(Icons.translate_rounded),
                              label: Text(s.sharingProvider),
                            ),
                            const SizedBox(height: Space.md),
                          ],
                          if (result.connectionState != ConnectionState.done)
                            const LinearProgressIndicator()
                          else if (chapter == null) ...[
                            Text(sharingError(s, result.error)),
                            TextButton(
                              onPressed: () => setState(
                                () => _chapter = widget.repository.prepare(
                                  widget.bookId,
                                  widget.chapterIndex,
                                ),
                              ),
                              child: Text(s.retry),
                            ),
                          ] else
                            ..._content(chapter),
                        ],
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content(SharedChapter chapter) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final preview = _preview;
    final locked = SecurityScope.maybeOf(context)?.session.adultLocked == true;
    final options =
        ReadingScope.maybeOf(context)?.sharedTranslation ?? widget.options;
    final restricted = chapter.mature || chapter.unclassified;
    if (restricted &&
        (locked || !options.showMature || !widget.options.showMature)) {
      return [
        ListTile(
          leading: const Icon(Icons.visibility_off_outlined),
          title: Text(
            chapter.unclassified ? s.sharingUnclassified : s.sharingMature,
          ),
          subtitle: Text(locked ? s.sharingLocked : s.sharingHidden),
        ),
      ];
    }
    Widget author(SharedEdition edition) => Wrap(
      spacing: Space.sm,
      runSpacing: Space.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(edition.engine),
        if (edition.contributor.trim().isNotEmpty)
          if (options.showContributorBadge)
            Chip(
              avatar: Icon(
                Icons.edit_note_rounded,
                semanticLabel: s.sharingName,
              ),
              label: Text(
                edition.contributor,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            )
          else
            Text(edition.contributor),
      ],
    );
    return [
      if (restricted)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.warning_amber_rounded),
          title: Text(
            chapter.unclassified ? s.sharingUnclassified : s.sharingMature,
          ),
          subtitle: Text(s.sharingNoModeration),
        ),
      MetadataLabel(chapter.title, maxLines: 2),
      Text(chapter.chapter, style: theme.textTheme.titleLarge),
      const SizedBox(height: Space.sm),
      Text(
        chapter.endpoint,
        style: theme.textTheme.bodySmall,
        textDirection: TextDirection.ltr,
      ),
      const SizedBox(height: Space.lg),
      TextField(
        controller: _language,
        maxLength: 12,
        enabled: !_busy,
        decoration: InputDecoration(
          labelText: s.readingRuleTo,
          helperText: s.sharingLanguage,
        ),
        onChanged: (_) {
          if (_matches != null || _preview != null) {
            setState(() {
              _matches = null;
              _preview = null;
            });
          }
        },
      ),
      FilledButton.icon(
        onPressed: _busy ? null : () => _act(chapter, SharingAction.lookup),
        icon: const Icon(Icons.search_rounded),
        label: Text(s.sharingFind),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_issue != null)
        Semantics(
          liveRegion: true,
          child: Text(
            sharingError(s, _issue),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
      if (preview != null) ...[
        const SizedBox(height: Space.lg),
        Text(s.sharingPreview, style: theme.textTheme.titleMedium),
        author(preview),
        SelectableText(preview.text.characters.take(1600).toString()),
        if (chapter.savedText == null)
          FilledButton(
            onPressed: _busy
                ? null
                : () => _act(chapter, SharingAction.save, preview),
            child: Text(s.sharingSave),
          )
        else
          Text(s.sharingExists),
      ],
      if (_matches case final results?) ...[
        if (results.isEmpty) Text(s.sharingNoMatch(_searched ?? '')),
        for (final result in results)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: author(result),
            subtitle: Text(
              [
                s.readingRuleLanguagePair(result.from, result.to),
                s.sharingStats(
                  result.rating.toStringAsFixed(1),
                  result.downloads.toString(),
                ),
              ].join(' · '),
            ),
            trailing: const Icon(Icons.visibility_outlined),
            onTap: _busy
                ? null
                : () => _act(chapter, SharingAction.download, result),
          ),
      ],
      if (chapter.savedText case final saved?) ...[
        const Divider(),
        Text(s.sharingLocal, style: theme.textTheme.titleMedium),
        Text(
          saved.characters.take(480).toString(),
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
        ),
        OutlinedButton.icon(
          onPressed: _busy || _published || _ambiguous
              ? null
              : () => _act(chapter, SharingAction.share),
          icon: const Icon(Icons.cloud_upload_outlined),
          label: Text(_published ? s.sharingPublished : s.sharingPublish),
        ),
      ],
    ];
  }
}
