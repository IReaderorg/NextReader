part of 'translation_sheet.dart';

typedef _FollowingApproval = ({
  NextTranslation chapter,
  TranslationSettings settings,
  bool useGlossary,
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
            title: Text(
              s.chapterLanguageAdd(
                chapter.title.isEmpty
                    ? s.savedTranslationChapter(chapter.chapterIndex + 1)
                    : chapter.title,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (settings.server case final server?) ...[
                  Text(server.provider.localizedLabel(s)),
                  Text(s.readingRuleLanguagePair(server.source, server.target)),
                ],
                Text(s.chapterLanguageDisclosure),
              ],
            ),
            value:
                _nextApproval?.chapter == chapter &&
                _nextApproval?.useGlossary == _useGlossary &&
                identical(_nextApproval?.settings, settings),
            onChanged: (value) => _approveNext(
              value == true
                  ? (
                      chapter: chapter,
                      settings: settings,
                      useGlossary: _useGlossary,
                    )
                  : null,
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
        _save &&
        _queueing &&
        task.id == _job &&
        task.id.isNotEmpty &&
        task.foreground &&
        task.saved &&
        task.status == TranslationTaskStatus.completed &&
        task.bookId == _opened.bookId &&
        task.chapterIndex == _originalSelection.single &&
        approval.chapter.identity.isNotEmpty &&
        approval.chapter.chapterIndex == _originalSelection.single + 1 &&
        task.revision == _requestRevision &&
        task.revision == approval.settings.rules.revision &&
        task.useGlossary == approval.useGlossary &&
        task.useGlossary == _useGlossary;
    if (!current()) return;
    try {
      await (widget.service as FollowingTranslation).enqueueNext(
        foreground: task,
        approvedChapter: approval.chapter,
        apiKey: _key.text.trim(),
        stillApproved: current,
      );
      TranslationNotificationMonitor.kick();
      if (mounted && current()) {
        notify(context, context.l10n.chapterLanguageQueued);
      }
    } catch (_) {
      // Keep the completed foreground translation even on uncertain delivery.
      if (mounted && current()) {
        notify(context, context.l10n.chapterLanguageSkipped);
      }
    }
  }
}
