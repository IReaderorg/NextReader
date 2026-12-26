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
  final session = security?.coverSession;
  return Navigator.of(context).push<SharedChoice>(
    MaterialPageRoute(
      builder: (_) => _SharedChapterPage(
        repository: repository,
        bookId: bookId,
        chapterIndex: chapterIndex,
        options: options,
        sameSession: (context) =>
            identical(SecurityScope.maybeOf(context), security) &&
            identical(ReadingScope.maybeOf(context), reading) &&
            security?.coverSession == session &&
            security?.sealed != true &&
            reading?.incognito != true &&
            (reading == null || identical(reading.sharedTranslation, options)),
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
    required this.sameSession,
    required this.language,
    required this.offerProvider,
  });

  final SharedTranslations repository;
  final int bookId;
  final int chapterIndex;
  final SharingOptions options;
  final bool Function(BuildContext) sameSession;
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
  bool _existingCopy = false;
  bool _revoked = false;
  ModalRoute<dynamic>? _confirmation;
  Object? _issue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.sameSession(context)) return;
    _revoked = true;
    _preview = null;
    _matches = null;
    final dialog = _confirmation;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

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
    if (_busy || _revoked || _confirmation != null) return;
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        !_revoked &&
        widget.sameSession(context) &&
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
    if (share && (_published || _ambiguous || chapter.savedText == null)) {
      return;
    }
    if (action == SharingAction.save &&
        (_existingCopy ||
            chapter.savedText != null ||
            edition == null ||
            edition != _preview)) {
      return;
    }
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
    final destination = '\u2066${chapter.endpoint}\u2069';
    final detail = [
      switch (action) {
        SharingAction.share => s.sharingPublic(destination),
        SharingAction.lookup => s.sharingLookupHint(destination, target),
        SharingAction.download => s.sharingDownloadHint(destination),
        SharingAction.save => s.sharingSaveHint(destination),
      },
      chapter.title,
      if (chapter.author.isNotEmpty) ...[s.author, chapter.author],
      chapter.chapter,
      if (edition != null) ...[
        s.readingRuleLanguagePair(edition.from, edition.to),
        edition.engine,
        if (edition.contributor.isNotEmpty) s.autoShareAs(edition.contributor),
      ],
      if (share) ...[
        chapter.savedEngine,
        target,
        if (widget.options.contributor.isNotEmpty)
          s.autoShareAs(widget.options.contributor),
        if (chapter.mature || chapter.unclassified) s.sharingNoModeration,
      ],
    ].where((part) => part.isNotEmpty).join('\n');
    FocusScope.of(context).unfocus();
    final accepted = await confirmReaderAction(
      context,
      approve,
      detail,
      action: approve,
      onRoute: (route) => _confirmation = route,
    );
    _confirmation = null;
    if (!accepted || !current() || _busy) return;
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
        stillApproved: current,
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
          if (rows.length != 1 ||
              rows.single.text.isEmpty ||
              rows.single.id != edition?.id ||
              rows.single.to != target ||
              rows.single.from != edition?.from ||
              rows.single.engine != edition?.engine ||
              rows.single.contributor != edition?.contributor) {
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
          if (error is SharingFailure && error.issue == SharingIssue.exists) {
            _existingCopy = true;
          }
          if (error is SharingFailure && error.issue == SharingIssue.changed) {
            _revoked = true;
            _matches = null;
            _preview = null;
          }
          if (share &&
              (error is! SharingFailure ||
                  error.issue == SharingIssue.partial ||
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
            child: locked || _revoked
                ? Center(
                    child: Text(locked ? s.catalogTextPrivacy : s.sharingChanged),
                  )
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
                          ] else if (chapter.bookId != widget.bookId ||
                              chapter.chapterIndex != widget.chapterIndex ||
                              chapter.endpoint.isEmpty)
                            Text(s.sharingChanged)
                          else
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
      if (chapter.author.isNotEmpty)
        MetadataLabel(chapter.author, maxLines: 2),
      Text(chapter.chapter, style: theme.textTheme.titleLarge),
      const SizedBox(height: Space.sm),
      SelectableText(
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
        Text(s.readingRuleLanguagePair(preview.from, preview.to)),
        SelectableText(preview.text.characters.take(1600).toString()),
        if (chapter.savedText == null && !_existingCopy)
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
        if (chapter.savedEngine.isNotEmpty) Text(chapter.savedEngine),
        if (chapter.savedLanguage case final language?) Text(language),
        if (widget.options.contributor.isNotEmpty)
          Text(s.autoShareAs(widget.options.contributor)),
        if (_ambiguous) Text(s.autoShareUncertain),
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
