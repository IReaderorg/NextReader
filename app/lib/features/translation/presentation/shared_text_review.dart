part of 'shared_chapter.dart';

extension _SharedTextReview on _SharedChapterPageState {
  Future<bool> _reviewText(
    SharedChapter chapter, {
    SharedEdition? edition,
    String? detail,
    String? action,
  }) async {
    if (_busy ||
        _revoked ||
        _confirmation != null ||
        ModalRoute.isCurrentOf(context) != true ||
        edition != null && edition != _preview) {
      return false;
    }
    _restricted = chapter.mature || chapter.unclassified;
    final review = _review;
    bool allowed() =>
        mounted &&
        _foreground &&
        !_revoked &&
        review == _review &&
        widget.sameSession(context) &&
        (!_restricted ||
            widget.options.showMature &&
                SecurityScope.maybeOf(context)?.session.adultLocked != true);
    if (!allowed()) return false;
    final saved = chapter.savedText;
    final compare = saved != null && edition != null && action == null;
    FocusScope.of(context).unfocus();
    try {
      return await showDialog<bool>(
            context: context,
            builder: (dialog) {
              final route = ModalRoute.of(dialog)!;
              if (!allowed()) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (route.isActive) route.navigator?.removeRoute(route);
                });
                return const SizedBox.shrink();
              }
              _confirmation = route;
              final s = dialog.l10n;
              final sections = [
                if (saved != null && (compare || edition == null))
                  _TextPassage(
                    title: s.sharingLocal,
                    metadata: [
                      if (chapter.savedEngine.isNotEmpty)
                        Text(chapter.savedEngine),
                      if (chapter.savedLanguage case final language?)
                        Text(language),
                    ],
                    text: saved,
                  ),
                if (edition != null)
                  _TextPassage(
                    title: s.sharingPreview,
                    metadata: [
                      _editionAuthor(
                        dialog,
                        edition,
                        widget.options.showContributorBadge,
                      ),
                      Text(s.readingRuleLanguagePair(edition.from, edition.to)),
                    ],
                    text: edition.text,
                  ),
              ];
              void finish(bool approved) {
                if (route.isCurrent && (!approved || allowed())) {
                  Navigator.pop(dialog, approved);
                }
              }

              return Dialog.fullscreen(
                child: Scaffold(
                  appBar: AppBar(
                    leading: CloseButton(onPressed: () => finish(false)),
                    title: Text(
                      action ??
                          (compare
                              ? s.libraryCareCompareEditions
                              : s.libraryCareReadEdition),
                    ),
                  ),
                  body: SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: compare ? 1160 : 680,
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(detail ?? chapter.chapter),
                              const Divider(),
                              if (compare) Text(s.sharingExists),
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final wide =
                                      compare &&
                                      constraints.maxWidth >=
                                          MediaQuery.textScalerOf(context)
                                              .scale(680);
                                  return Flex(
                                    direction: wide
                                        ? Axis.horizontal
                                        : Axis.vertical,
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: wide
                                        ? CrossAxisAlignment.start
                                        : CrossAxisAlignment.stretch,
                                    children: [
                                      for (final section in sections)
                                        if (wide)
                                          Expanded(
                                            child: Padding(
                                              padding:
                                                  const EdgeInsetsDirectional.only(
                                                    end: Space.md,
                                                  ),
                                              child: section,
                                            ),
                                          )
                                        else
                                          section,
                                    ],
                                  );
                                },
                              ),
                              if (action != null)
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  spacing: Space.sm,
                                  children: [
                                    TextButton(
                                      onPressed: () => finish(false),
                                      child: Text(s.cancel),
                                    ),
                                    FilledButton(
                                      onPressed: () => finish(true),
                                      child: Text(action),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ) ??
          false;
    } finally {
      _confirmation = null;
    }
  }
}

class _TextPassage extends StatefulWidget {
  const _TextPassage({
    required this.title,
    required this.metadata,
    required this.text,
  });

  final String title;
  final List<Widget> metadata;
  final String text;

  @override
  State<_TextPassage> createState() => _TextPassageState();
}

class _TextPassageState extends State<_TextPassage> {
  // Measure only visited pages. Keep the approved string intact, including
  // whitespace and multi-code-point characters at the page boundary.
  late final _characters = widget.text.characters.iterator;
  final _offsets = [0];
  int _page = 0;

  void _turn(int delta) {
    setState(() => _page += delta);
    Scrollable.ensureVisible(context);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_offsets.length == _page + 1) {
      var end = _offsets.last;
      for (var i = 0; i < 1200 && _characters.moveNext(); i++) {
        end += _characters.current.length;
      }
      _offsets.add(end);
    }
    final more = _offsets[_page + 1] < widget.text.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        Semantics(
          header: true,
          child: Text(
            widget.title,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ...widget.metadata,
        const SizedBox(height: Space.md),
        SelectableText(
          widget.text.substring(_offsets[_page], _offsets[_page + 1]),
          key: ValueKey(_page),
          textDirection: ChapterBody(text: widget.text).directionOf(context),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        if (_page > 0 || more)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: _page == 0 ? null : () => _turn(-1),
                child: Text(s.optionsPrevious),
              ),
              Semantics(
                liveRegion: true,
                child: Text(s.savedMediaPage(_page + 1)),
              ),
              TextButton(
                onPressed: more ? () => _turn(1) : null,
                child: Text(s.next),
              ),
            ],
          ),
        const SizedBox(height: Space.md),
      ],
    );
  }
}
