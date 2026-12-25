part of 'translation_sheet.dart';

typedef _FollowingApproval = ({
  NextTranslation chapter,
  TranslationSettings settings,
});

extension _FollowingChapter on _TranslationSheetState {
  bool get _nextPermitted =>
      _offerNext &&
      _activeReview &&
      widget.reading?.queueNextTranslation == true;

  bool get _canQueueNext => _nextPermitted && _visibleReview;

  Widget _followingChoice(TranslationSettings settings) =>
      FutureBuilder<NextTranslation?>(
        future: _nextReview ??= (widget.service as FollowingTranslation)
            .reviewNext(
              bookId: widget.bookId,
              chapterIndex: widget.chapterIndices.single,
              revision: settings.rules.revision,
            ),
        builder: (context, result) {
          final chapter = result.data;
          if (!_canQueueNext ||
              result.connectionState != ConnectionState.done ||
              chapter == null ||
              chapter.identity.isEmpty ||
              chapter.chapterIndex != widget.chapterIndices.single + 1) {
            return const SizedBox.shrink();
          }
          final s = context.l10n;
          return CheckboxListTile(
            key: const ValueKey('translate-following'),
            contentPadding: EdgeInsets.zero,
            title: Text(s.chapterLanguageAdd(chapter.title)),
            subtitle: Text(s.chapterLanguageDisclosure),
            value: _nextApproval?.chapter == chapter,
            onChanged: (value) => _approveNext(
              value == true ? (chapter: chapter, settings: settings) : null,
            ),
          );
        },
      );

  Future<void> _queueFollowing(
    _FollowingApproval approval,
    TranslationTask task,
  ) async {
    bool current() =>
        _canQueueNext &&
        _queueing &&
        task.id == _job &&
        task.id.isNotEmpty &&
        task.foreground &&
        task.saved &&
        task.status == TranslationTaskStatus.completed &&
        task.bookId == widget.bookId &&
        task.chapterIndex == widget.chapterIndices.single &&
        approval.chapter.chapterIndex == widget.chapterIndices.single + 1 &&
        task.revision == approval.settings.rules.revision &&
        task.useGlossary == _useGlossary;
    if (!current()) return;
    try {
      await (widget.service as FollowingTranslation).enqueueNext(
        foreground: task,
        approvedChapter: approval.chapter,
        apiKey: _key.text,
        stillApproved: current,
      );
      if (mounted && current()) {
        notify(context, context.l10n.chapterLanguageQueued);
      }
    } on TranslationFailure {
      // Keep the completed foreground translation even on uncertain delivery.
      if (mounted && current()) {
        notify(context, context.l10n.chapterLanguageSkipped);
      }
    }
  }
}
