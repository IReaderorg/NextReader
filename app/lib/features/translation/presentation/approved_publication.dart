part of 'translation_sheet.dart';

typedef _Approval = ({SharedChapter chapter, TranslationSettings settings});

extension _ApprovedPublication on _TranslationSheetState {
  bool get _permitted =>
      _activeReview &&
      widget.publication != null &&
      _options?.autoShare == true &&
      _options!.contributor.trim().isNotEmpty &&
      identical(_options, widget.reading?.sharedTranslation);

  bool get _canPublish => _permitted && _visibleReview;

  bool _eligibleEngine(TranslationProviderKind provider) =>
      _options?.aiOnly == false ||
      const {
        TranslationProviderKind.openAi,
        TranslationProviderKind.deepSeek,
        TranslationProviderKind.ollama,
        TranslationProviderKind.gemini,
        TranslationProviderKind.huggingFace,
      }.contains(provider);

  Future<SharedChapter?> _preparePublication() async {
    if (!_canPublish) return null;
    try {
      final chapter = await widget.publication!.prepare(
        widget.bookId,
        widget.chapterIndices.single,
      );
      if (!_canPublish ||
          chapter.mature ||
          chapter.unclassified ||
          chapter.sourceIdentity.isEmpty ||
          chapter.endpoint.isEmpty ||
          chapter.bookId != widget.bookId ||
          chapter.chapterIndex != widget.chapterIndices.single) {
        return null;
      }
      return chapter;
    } catch (_) {
      // Optional community configuration must not block local translation.
      return null;
    }
  }

  Widget _publicationChoice(
    TranslationSettings settings,
    TranslationServer server,
  ) => FutureBuilder<SharedChapter?>(
    future: _review ??= _preparePublication(),
    builder: (context, result) {
      final chapter = result.data;
      if (chapter == null ||
          !_canPublish ||
          result.connectionState != ConnectionState.done) {
        return const SizedBox.shrink();
      }
      final s = context.l10n;
      return CheckboxListTile(
        key: const Key('publish-after-save'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(s.autoShareChapter),
        subtitle: Text(
          [
            s.libraryCareShareNew('\u2066${chapter.endpoint}\u2069'),
            s.autoShareDisclosure,
            chapter.title,
            if (chapter.author.isNotEmpty) ...[s.author, chapter.author],
            chapter.chapter,
            s.readingRuleLanguagePair(server.source, server.target),
            server.provider.localizedLabel(s),
            s.autoShareAs(_options!.contributor),
            if (chapter.savedText != null)
              s.libraryCarePreviousEdition,
          ].where((part) => part.isNotEmpty).join('\n'),
        ),
        value: _approvalToPublish != null,
        onChanged: (value) => _approve(
          value == true ? (chapter: chapter, settings: settings) : null,
        ),
      );
    },
  );

  Future<void> _publish(
    _Approval approval,
    TranslationTask task,
    String text,
  ) async {
    if (!_canPublish) return;
    final before = approval.chapter;
    final server = approval.settings.server!;
    final repository = widget.publication!;
    try {
      if (!task.foreground ||
          !task.saved ||
          task.status != TranslationTaskStatus.completed ||
          task.id.isEmpty ||
          task.id != _job ||
          task.id == before.savedJob ||
          task.bookId != before.bookId ||
          task.chapterIndex != before.chapterIndex ||
          task.revision != approval.settings.rules.revision ||
          task.useGlossary != _useGlossary ||
          text.isEmpty ||
          !_eligibleEngine(server.provider)) {
        throw const SharingFailure(SharingIssue.changed);
      }
      final after = await _preparePublication();
      if (!_canPublish) return;
      if (after == null ||
          !identical(repository, widget.publication) ||
          after.sourceIdentity != before.sourceIdentity ||
          after.endpoint != before.endpoint ||
          after.revision != before.revision ||
          after.title != before.title ||
          after.author != before.author ||
          after.chapter != before.chapter ||
          after.savedEngine.isEmpty ||
          after.savedJob != task.id ||
          after.savedText != text ||
          after.identity.isEmpty ||
          after.savedLanguage != server.target) {
        throw const SharingFailure(SharingIssue.changed);
      }
      final current = await widget.repository.load();
      if (!_canPublish) return;
      if (current.rules.revision != task.revision ||
          current.server?.provider != server.provider ||
          current.server?.endpoint != server.endpoint ||
          current.server?.model != server.model ||
          current.server?.source != server.source ||
          current.server?.target != server.target) {
        throw const SharingFailure(SharingIssue.changed);
      }
      await repository.run(
        after,
        action: SharingAction.share,
        target: server.target,
        options: _options!,
        foregroundJob: task.id,
        stillApproved: () =>
            _canPublish &&
            identical(repository, widget.publication) &&
            task.id == _job &&
            _publishing,
      );
      if (mounted && _canPublish) {
        notify(context, context.l10n.sharingPublished);
      }
    } catch (error) {
      if (!mounted || !_canPublish) return;
      final s = context.l10n;
      notify(
        context,
        error is SharingFailure && error.issue != SharingIssue.unavailable
            ? sharingError(s, error)
            : s.autoShareUncertain,
      );
    }
  }
}
