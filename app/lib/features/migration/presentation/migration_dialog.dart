import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/chapter_actions/chapter_view.dart'
    show ChapterSearch;
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart' show InstalledSource;
import '../../sources/domain/source.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/shared.dart' show SourceIssueLabel;
import '../domain/migration.dart';

part 'review_chapters.dart';
part 'match_picker.dart';

Future<bool> showMigration(
  BuildContext context, {
  required Book book,
  required SourceLibrary service,
  required MigrationOrigin origin,
  required int? revision,
  bool Function()? active,
  BookMatch? target,
  Future<void> Function()? confirmTarget,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final preferences = ReadingScope.maybeOf(context);
  final owner = ModalRoute.of(context);
  bool permitted() =>
      context.mounted &&
      owner?.isActive == true &&
      security?.sealed != true &&
      security?.coverSession == session &&
      preferences?.incognito != true &&
      active?.call() != false;
  if (!permitted() || owner?.isCurrent != true) return false;
  if (target != null) {
    final url = target.book.url;
    if (url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.origin != target.source.base.origin ||
        target.source.adult ||
        active == null ||
        confirmTarget == null) {
      return false;
    }
  }
  final sources = target == null
      ? await service.migrationSources()
      : <Source>[target.source];
  if (!permitted()) return false;
  final original =
      target == null && origin.sourceId == null && origin.legacySourceId != null
      ? await service.legacySuggestion(book.id, sources)
      : null;
  if (!context.mounted || !permitted() || owner?.isCurrent != true) {
    return false;
  }
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _guardMigration(
          service,
          permitted,
          _Migrate(
            book: book,
            origin: origin,
            service: service,
            sources: sources,
            target: target,
            original: original == null
                ? null
                : (
                    source: original.source,
                    book: (
                      title: book.title,
                      author: book.author,
                      url: original.url,
                    ),
                  ),
            confirmTarget: confirmTarget,
            active: permitted,
            revision: revision,
          ),
        ),
      ) ??
      false;
}

Widget _guardMigration(
  SourceLibrary service,
  bool Function() active,
  Widget child,
) {
  return StreamBuilder<void>(
    stream: service.registry.changes,
    builder: (context, _) {
      final security = SecurityScope.maybeOf(context);
      final preferences = ReadingScope.maybeOf(context);
      if (security?.sealed != true &&
          preferences?.incognito != true &&
          active()) {
        return child;
      }
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    },
  );
}

class _Migrate extends StatefulWidget {
  const _Migrate({
    required this.book,
    required this.origin,
    required this.service,
    required this.sources,
    required this.original,
    required this.target,
    required this.confirmTarget,
    required this.revision,
    required this.active,
  });
  final bool Function() active;
  final Book book;
  final MigrationOrigin origin;
  final SourceLibrary service;
  final List<Source> sources;
  final BookMatch? original;
  final BookMatch? target;
  final Future<void> Function()? confirmTarget;
  final int? revision;
  int? get undoRevision => origin.canUndo ? revision : null;
  @override
  State<_Migrate> createState() => _MigrateState();
}

class _MigrateState extends State<_Migrate> {
  late final query = TextEditingController(text: widget.book.title);
  final _chapters = GlobalKey<_ReviewChaptersState>();
  late final List<InstalledSource> _entries;
  late final StreamSubscription<void> _changes;
  ModalRoute<dynamic>? _confirmation;
  String _searched = '';
  bool _filtered = false;
  bool _stale = false;
  bool _leaving = false;
  bool showOriginal = false;
  Source? chosen;
  Results? results;
  MigrationReview? review;
  MigrationReview? approved;
  int page = 1;
  SourceIssue? problem;
  bool busy = false;
  bool writing = false;

  @override
  void initState() {
    super.initState();
    _entries = widget.service.registry.entries;
    _changes = widget.service.registry.changes.listen((_) {
      if (!mounted || writing) return;
      final source = review?.source ?? chosen;
      if (source != null && !_installed(source)) {
        setState(() {
          approved = null;
          problem = SourceIssue.changed;
          _stale = review != null;
        });
      }
    });
  }

  bool _installed(Source source) {
    final entry = widget.service.registry.find(source.id);
    return entry != null &&
        entry.enabled &&
        identical(entry.source, source) &&
        _entries.contains(entry);
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    final confirmation = _confirmation;
    if (confirmation != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (confirmation.isActive) {
          confirmation.navigator?.removeRoute(confirmation);
        }
      });
    }
    query.dispose();
    super.dispose();
  }

  Future<void> _perform(
    Future<void> Function() request, {
    bool apply = false,
  }) async {
    if (busy || !_active() || ModalRoute.isCurrentOf(context) != true) return;
    setState(() {
      busy = true;
      writing = apply;
      problem = null;
    });
    try {
      await request();
      if (mounted && apply) {
        final route = ModalRoute.of<bool>(context);
        if (route != null && route.isCurrent) {
          Navigator.of(context).pop(true);
        } else if (route != null && route.isActive) {
          route.navigator?.removeRoute(route, true);
        }
      }
    } catch (error) {
      if (!mounted) return;
      approved = null;
      if (review != null) _stale = true;
      problem = error is SourceFailure
          ? error.issue
          : apply
          ? SourceIssue.migrationApply
          : SourceIssue.migrationLoad;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          writing = false;
        });
      }
    }
  }

  Future<void> _search([int next = 1]) => _perform(() async {
    final term = query.text.trim();
    if (!_installed(chosen!)) throw const SourceFailure(SourceIssue.changed);
    final data = await widget.service.findReplacement(
      chosen!,
      term,
      next,
      cancelled: () => !_active(),
    );
    if (!_active() || term != query.text.trim()) return;
    if (data.errors.isNotEmpty) throw SourceFailure(data.errors.first.issue);
    _searched = term;
    results = data;
    page = next;
  });

  bool _active() => mounted && !_leaving && widget.active();

  Future<void> _confirmOrigin() async {
    final id = widget.book.id;
    if (widget.revision == null) {
      if (await widget.service.migrationOrigin(id) != widget.origin) {
        throw const SourceFailure(SourceIssue.changed);
      }
    } else {
      // Check just the active link, without loading every chapter again.
      final link = (await widget.service.library.refreshTargets([id]))
          .firstOrNull;
      if (link == null ||
          link.bookId != id ||
          link.revision != widget.revision ||
          (widget.origin.sourceId != null &&
              widget.origin.sourceId != link.sourceId) ||
          (widget.origin.bookUrl != null &&
              widget.origin.bookUrl != link.book.url.toString())) {
        throw const SourceFailure(SourceIssue.changed);
      }
    }
    if (!_active()) throw const SourceFailure(SourceIssue.changed);
  }

  Future<void> _confirmSavedTarget() async {
    await _confirmOrigin();
    if (showOriginal) {
      final match = await widget.service.legacySuggestion(
        widget.book.id,
        widget.sources,
      );
      if (!_active() ||
          match == null ||
          !identical(match.source, widget.original?.source) ||
          match.url != widget.original?.book.url) {
        throw const SourceFailure(SourceIssue.changed);
      }
      return;
    }
    if (widget.target == null) return;
    if (!_active()) throw const SourceFailure(SourceIssue.changed);
    try {
      await widget.confirmTarget!();
    } catch (_) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (!_active()) throw const SourceFailure(SourceIssue.changed);
  }

  Future<void> _pick(BookMatch match) => _perform(() async {
    if (!_installed(match.source)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    await _confirmSavedTarget();
    if (!_active()) return;
    final next = await widget.service.prepareMigration(
      widget.book.id,
      match,
      active: _active,
    );
    if (_active()) {
      review = next;
      _filtered = false;
      _stale = false;
      approved = null;
    }
  });

  Future<void> _assign(MigrationRow row) async {
    if (busy ||
        _stale ||
        !_active() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final current = review!;
    final choice = await sheet<int>(
      context,
      _guardMigration(
        widget.service,
        widget.active,
        _MatchPicker(current, row),
      ),
    );
    if (!_active() || _stale || choice == null || !identical(current, review)) {
      return;
    }
    final choices = {...current.choices};
    if (choice == -2) {
      if (!choices.containsKey(row.index)) return;
      choices.remove(row.index);
    } else {
      final target = choice == -1 ? null : choice;
      if (choices.containsKey(row.index) && choices[row.index] == target) {
        return;
      }
      choices[row.index] = target;
    }
    await _revise(current, choices);
  }

  // Rebuild a local preview with the same target snapshot. Never transfer an
  // ordinal choice to a renamed or reordered chapter of the original book.
  Future<void> _revise(MigrationReview current, Map<int, int?> choices) =>
      _perform(() async {
        approved = null;
        await _confirmOrigin();
        if (!_installed(current.source)) {
          throw const SourceFailure(SourceIssue.changed);
        }
        if (!_active() || !identical(review, current)) return;
        final next = await widget.service.reviseMigration(current, choices);
        if (!_active() || !identical(review, current)) return;
        final before = current.plan.rows;
        final after = next.plan.rows;
        if (before.length != after.length) {
          throw const SourceFailure(SourceIssue.changed);
        }
        for (var i = 0; i < before.length; i++) {
          if (before[i].index != after[i].index ||
              before[i].title != after[i].title) {
            throw const SourceFailure(SourceIssue.changed);
          }
        }
        review = next;
        _stale = false;
      });

  Future<void> _apply(MigrationReview plan) => _perform(() async {
    if (_filtered ||
        _stale ||
        !_installed(plan.source) ||
        !identical(approved, plan) ||
        !identical(review, plan) ||
        plan.plan.matched == 0) {
      throw const SourceFailure(SourceIssue.changed);
    }
    approved = null;
    await _confirmSavedTarget();
    if (!mounted ||
        !_active() ||
        _filtered ||
        _stale ||
        !identical(review, plan) ||
        ModalRoute.isCurrentOf(context) != true) {
      throw const SourceFailure(SourceIssue.changed);
    }
    await widget.service.migrate(plan, active: _active);
  }, apply: true);

  Future<void> _undo() async {
    if (busy ||
        !_active() ||
        widget.undoRevision == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final s = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      s.migrationUndoTitle,
      [
        s.bookFlowLibraryBook(widget.book.id, widget.book.title),
        ?widget.origin.sourceId,
        s.migrationUndoDetail,
      ].join('\n\n'),
      action: s.undo,
      onRoute: (route) => _confirmation = route,
    );
    _confirmation = null;
    if (!confirmed || !_active()) return;
    await _perform(() async {
      await _confirmOrigin();
      await widget.service.undoMigration(
        widget.book.id,
        widget.undoRevision!,
        active: _active,
      );
    }, apply: true);
  }

  Future<void> _back({bool close = false}) async {
    if (writing || !_active() || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (review?.choices.isNotEmpty == true) {
      final s = context.l10n;
      final discard = await confirmReaderAction(
        context,
        s.providerDiscard,
        s.bookFlowDiscardMigration,
        action: s.bookFlowDiscardDraft,
        onRoute: (route) => _confirmation = route,
      );
      _confirmation = null;
      if (!discard) return;
    }
    if (!mounted ||
        !_active() ||
        writing ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (close || busy) {
      _leaving = true;
      Navigator.of(context).pop();
      return;
    }
    if (review == null && showOriginal) {
      setState(() {
        showOriginal = false;
        problem = null;
      });
      return;
    }
    if (review == null && results == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        problem = null;
        if (review != null) {
          approved = null;
          _stale = false;
          _filtered = false;
          review = null;
        } else {
          results = null;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final plan = review;
    final found = results;
    final target = showOriginal ? widget.original : widget.target;
    return PopScope<bool>(
      canPop: !writing && plan == null && found == null && !showOriginal,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _leaving = true;
        } else if (!writing) {
          unawaited(_back());
        }
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(
          horizontal: Space.xl,
          vertical: Space.lg,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Space.lg),
        ),
        child: SizedBox(
          width: 480,
          height: MediaQuery.sizeOf(context).height * .85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: Space.lg,
                  end: Space.xs,
                  top: Space.xs,
                  bottom: Space.xs,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.swap_horiz_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        plan == null ? s.migrate : s.migrationReview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: type.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: s.close,
                      onPressed: writing ? null : () => _back(close: true),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              if (busy)
                const LinearProgressIndicator()
              else
                const Divider(height: 1),
              Expanded(
                child: IgnorePointer(
                  ignoring: busy,
                  child: plan != null
                      ? _ReviewChapters(
                          key: _chapters,
                          review: plan,
                          book: widget.book,
                          origin: widget.origin,
                          onChoose: _assign,
                          busy: busy || _stale,
                          onFiltered: (filtered) {
                            if (!mounted ||
                                review == null ||
                                _filtered == filtered) {
                              return;
                            }
                            setState(() {
                              _filtered = filtered;
                              approved = null;
                            });
                          },
                        )
                      : target != null
                      ? _savedEdition(target)
                      : found != null
                      ? _searchResults(found)
                      : _sources(),
                ),
              ),
              if (problem != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.lg,
                    vertical: Space.xs,
                  ),
                  child: Text(
                    problem!.label(s),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const Divider(height: 1),
              if (plan != null && !_stale && _filtered)
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () => _chapters.currentState?.clearFilters(),
                  icon: const Icon(Icons.filter_alt_off_outlined),
                  label: Text(
                    s.bookFlowMigrationClear,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              else if (plan != null && !_stale && plan.plan.matched > 0)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .18,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        s.bookFlowReviewedMigration,
                        style: type.bodyMedium,
                      ),
                      value: identical(approved, plan),
                      onChanged: busy
                          ? null
                          : (checked) {
                              if (busy ||
                                  _filtered ||
                                  _stale ||
                                  !_active() ||
                                  !identical(review, plan)) {
                                return;
                              }
                              setState(
                                () => approved = checked == true ? plan : null,
                              );
                            },
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: Space.sm,
                  children: [
                    TextButton(
                      onPressed: busy ? null : () => _back(),
                      child: Text(
                        found == null && plan == null && !showOriginal
                            ? s.cancel
                            : s.back,
                      ),
                    ),
                    if (plan != null &&
                        _stale &&
                        problem != SourceIssue.changed &&
                        _installed(plan.source))
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => _revise(plan, plan.choices),
                        child: Text(s.refresh),
                      )
                    else if (plan != null)
                      FilledButton(
                        onPressed:
                            busy ||
                                _stale ||
                                _filtered ||
                                !identical(approved, plan)
                            ? null
                            : () => _apply(plan),
                        child: Text(s.migrate),
                      )
                    else if (target != null)
                      FilledButton(
                        onPressed: busy ? null : () => _pick(target),
                        child: Text(s.editionSwitchReview),
                      )
                    else if (found == null && widget.sources.isNotEmpty)
                      FilledButton(
                        onPressed: busy || chosen == null
                            ? null
                            : () => _search(),
                        child: Text(s.migrationFind),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _savedEdition(BookMatch target) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final origins = {
      target.book.url.origin,
      ...target.source.effectiveOrigins,
      ...target.source.coverOrigins,
    };
    return ListView(
      padding: const EdgeInsets.all(Space.lg),
      children: [
        _EditionComparison(
          book: widget.book,
          origin: widget.origin,
          target: target,
        ),
        const SizedBox(height: Space.lg),
        if (showOriginal) ...[
          SelectableText(
            target.book.url.toString(),
            textDirection: TextDirection.ltr,
          ),
          const SizedBox(height: Space.lg),
        ],
        Text(s.editionSwitchConsent(target.source.name), style: type.bodyLarge),
        const SizedBox(height: Space.sm),
        for (final origin in origins)
          Text(
            origin,
            textDirection: TextDirection.ltr,
            style: type.bodyMedium,
          ),
      ],
    );
  }

  Widget _sources() => RadioGroup<Source>(
    groupValue: chosen,
    onChanged: (source) {
      if (!busy) setState(() => chosen = source);
    },
    child: ListView.builder(
      key: const PageStorageKey('migration-sources'),
      itemCount: widget.sources.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.original case final original?)
                ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: Text(
                    context.l10n.legacySourceSuggestion(original.source.name),
                  ),
                  subtitle: Text(
                    original.book.url.host,
                    textDirection: TextDirection.ltr,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => setState(() {
                    problem = null;
                    showOriginal = true;
                  }),
                ),
              if (widget.undoRevision != null)
                ListTile(
                  onTap: _undo,
                  leading: const Icon(Icons.undo_rounded),
                  title: Text(context.l10n.migrationUndo),
                ),
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Text(
                  widget.sources.isEmpty
                      ? context.l10n.migrationNoSources
                      : context.l10n.selectMigrationSource,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ),
              if (widget.sources.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.lg,
                    vertical: Space.xs,
                  ),
                  child: _queryField(),
                ),
            ],
          );
        }
        final source = widget.sources[index - 1];
        return RadioListTile<Source>(
          title: Text(source.name),
          subtitle: Text('${source.language} · ${source.base.host}'),
          value: source,
        );
      },
    ),
  );

  Widget _queryField() => TextField(
    controller: query,
    readOnly: busy,
    onChanged: (_) {
      if (results != null) setState(() {});
    },
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      labelText: context.l10n.bookTitle,
      border: const OutlineInputBorder(),
      suffixIcon: IconButton(
        tooltip: context.l10n.search,
        onPressed: chosen == null ? null : () => _search(),
        icon: const Icon(Icons.search),
      ),
    ),
    onSubmitted: chosen == null ? null : (_) => _search(),
  );

  Widget _searchResults(Results found) => ListView.builder(
    key: PageStorageKey((chosen?.id, _searched, page)),
    itemCount: _searched == query.text.trim() ? found.matches.length + 2 : 1,
    itemBuilder: (context, i) {
      if (i == 0) {
        return Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: _queryField(),
        );
      }
      if (i > found.matches.length) {
        return Column(
          children: [
            if (found.matches.isEmpty) Text(context.l10n.migrationNone),
            Wrap(
              children: [
                if (page > 1)
                  TextButton(
                    onPressed: () => _search(page - 1),
                    child: Text(context.l10n.optionsPrevious),
                  ),
                if (found.nextSources.isNotEmpty)
                  TextButton(
                    onPressed: () => _search(page + 1),
                    child: Text(context.l10n.next),
                  ),
              ],
            ),
          ],
        );
      }
      final match = found.matches[i - 1];
      return ListTile(
        title: Text(match.book.title),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (match.book.author.isNotEmpty) Text(match.book.author),
            Text(match.source.name),
            Text(match.book.url.host, textDirection: TextDirection.ltr),
          ],
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _pick(match),
      );
    },
  );
}
