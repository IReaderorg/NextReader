import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../library/domain/library.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/shared.dart' show SourceIssueLabel;
import '../domain/migration.dart';

part 'review_chapters.dart';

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
  if (target != null) {
    final url = target.book.url;
    if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty ||
        url.hasFragment || url.origin != target.source.base.origin ||
        target.source.adult || active == null || confirmTarget == null) {
      return false;
    }
  }
  final sources = target == null
      ? await service.migrationSources()
      : <Source>[target.source];
  final original = target == null && origin.sourceId == null && origin.legacySourceId != null
      ? await service.legacySuggestion(book.id, sources)
      : null;
  if (!context.mounted ||
      active?.call() == false ||
      ModalRoute.of(context)?.isCurrent != true) {
    return false;
  }
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _guardMigration(
          service,
          active,
          _Migrate(
            book: book,
            origin: origin,
            service: service,
            sources: sources,
            target: target,
            original: original == null ? null : (
              source: original.source,
              book: (title: book.title, author: book.author, url: original.url),
            ),
            confirmTarget: confirmTarget,
            active: active,
            undoRevision: origin.canUndo ? revision : null,
          ),
        ),
      ) ??
      false;
}

Widget _guardMigration(
  SourceLibrary service,
  bool Function()? active,
  Widget child,
) {
  if (active == null) return child;
  return StreamBuilder<void>(
    stream: service.registry.changes,
    builder: (context, _) {
      final security = SecurityScope.maybeOf(context);
      final preferences = ReadingScope.maybeOf(context);
      if (security?.sealed != true && preferences?.incognito != true && active()) {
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
    required this.undoRevision,
    required this.active,
  });
  final bool Function()? active;
  final Book book;
  final MigrationOrigin origin;
  final SourceLibrary service;
  final List<Source> sources;
  final BookMatch? original;
  final BookMatch? target;
  final Future<void> Function()? confirmTarget;
  final int? undoRevision;
  @override
  State<_Migrate> createState() => _MigrateState();
}

class _MigrateState extends State<_Migrate> {
  late final query = TextEditingController(text: widget.book.title);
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
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> _perform(
    Future<void> Function() request, {
    bool apply = false,
  }) async {
    if (busy || widget.active?.call() == false) return;
    setState(() {
      busy = true;
      writing = apply;
      problem = null;
    });
    try {
      await request();
      if (mounted && apply) Navigator.of(context).pop(true);
    } catch (error) {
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
    final data = await widget.service.findReplacement(
      chosen!,
      query.text,
      next,
      cancelled: () => !mounted || widget.active?.call() == false,
    );
    if (data.errors.isNotEmpty) throw SourceFailure(data.errors.first.issue);
    results = data;
    page = next;
  });

  bool _active() => mounted && widget.active?.call() != false;

  Future<void> _confirmSavedTarget() async {
    if (showOriginal) {
      final match = await widget.service.legacySuggestion(widget.book.id, widget.sources);
      if (!_active() || match == null || !identical(match.source, widget.original?.source) ||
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
    await _confirmSavedTarget();
    if (!_active()) return;
    final next = await widget.service.prepareMigration(
      widget.book.id,
      match,
      active: _active,
    );
    if (_active()) review = next;
  });

  Future<void> _assign(MigrationRow row) async {
    if (busy || !_active()) return;
    final current = review!;
    final choice = await sheet<int>(
      context,
      _guardMigration(
        widget.service,
        widget.active,
        _MatchPicker(current, row),
      ),
    );
    if (!_active() || choice == null || !identical(current, review)) return;
    await _perform(() async {
      approved = null;
      final choices = {...current.choices};
      if (choice == -2) {
        choices.remove(row.index);
      } else {
        choices[row.index] = choice == -1 ? null : choice;
      }
      review = await widget.service.reviseMigration(current, choices);
    });
  }

  Future<void> _apply(MigrationReview plan) => _perform(() async {
    if (!identical(approved, plan) ||
        !identical(review, plan) ||
        plan.plan.matched == 0) {
      throw const SourceFailure(SourceIssue.changed);
    }
    approved = null;
    await _confirmSavedTarget();
    if (!_active() || !identical(review, plan)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    await widget.service.migrate(plan, active: _active);
  }, apply: true);

  Future<void> _undo() async {
    final s = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      s.migrationUndoTitle,
      s.migrationUndoDetail,
      action: s.undo,
    );
    if (!confirmed || !mounted) return;
    await _perform(() async {
      await widget.service.undoMigration(
        widget.book.id,
        widget.undoRevision!,
        active: widget.active,
      );
    }, apply: true);
  }

  void _back() {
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
    return PopScope(
      canPop: !writing,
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
                        style: type.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: s.close,
                      onPressed: writing ? null : () => Navigator.pop(context),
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
                          review: plan,
                          book: widget.book,
                          origin: widget.origin,
                          onChoose: _assign,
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
              if (plan != null && plan.plan.matched > 0)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .18,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(s.bookFlowReviewedMigration, style: type.bodyMedium),
                      value: identical(approved, plan),
                      onChanged: busy
                          ? null
                          : (checked) {
                              if (busy || !identical(review, plan)) return;
                              setState(() => approved = checked == true ? plan : null);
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
                      onPressed: busy ? null : _back,
                      child: Text(found == null && plan == null && !showOriginal ? s.cancel : s.back),
                    ),
                    if (plan != null)
                      FilledButton(
                        onPressed: busy || !identical(approved, plan)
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
          SelectableText(target.book.url.toString(), textDirection: TextDirection.ltr),
          const SizedBox(height: Space.lg),
        ],
        Text(s.editionSwitchConsent(target.source.name), style: type.bodyLarge),
        const SizedBox(height: Space.sm),
        for (final origin in origins)
          Text(origin, textDirection: TextDirection.ltr, style: type.bodyMedium),
      ],
    );
  }

  Widget _sources() => RadioGroup<Source>(
    groupValue: chosen,
    onChanged: (source) => setState(() => chosen = source),
    child: ListView.builder(
      itemCount: widget.sources.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.original case final original?)
                ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: Text(context.l10n.legacySourceSuggestion(original.source.name)),
                  subtitle: Text(original.book.url.host, textDirection: TextDirection.ltr),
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
    itemCount: found.matches.length + 2,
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
