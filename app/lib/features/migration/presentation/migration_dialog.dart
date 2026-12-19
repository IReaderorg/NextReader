import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../library/domain/library.dart';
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
}) async {
  final sources = await service.migrationSources();
  if (!context.mounted) return false;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _Migrate(
          book: book,
          service: service,
          sources: sources,
          undoRevision: origin.canUndo ? revision : null,
        ),
      ) ??
      false;
}

class _Migrate extends StatefulWidget {
  const _Migrate({
    required this.book,
    required this.service,
    required this.sources,
    required this.undoRevision,
  });
  final Book book;
  final SourceLibrary service;
  final List<Source> sources;
  final int? undoRevision;
  @override
  State<_Migrate> createState() => _MigrateState();
}

class _MigrateState extends State<_Migrate> {
  late final query = TextEditingController(text: widget.book.title);
  Source? chosen;
  Results? results;
  MigrationReview? review;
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
    if (busy) return;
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
      cancelled: () => !mounted,
    );
    if (data.errors.isNotEmpty) throw SourceFailure(data.errors.first.issue);
    results = data;
    page = next;
  });

  Future<void> _pick(BookMatch match) => _perform(() async {
    review = await widget.service.prepareMigration(widget.book.id, match);
  });

  Future<void> _assign(MigrationRow row) async {
    final current = review!;
    final choice = await sheet<int>(context, _MatchPicker(current, row));
    if (!mounted || choice == null) return;
    await _perform(() async {
      final choices = {...current.choices};
      if (choice == -2) {
        choices.remove(row.index);
      } else {
        choices[row.index] = choice == -1 ? null : choice;
      }
      review = await widget.service.reviseMigration(current, choices);
    });
  }

  Future<void> _undo() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Undo migration?'),
        content: const Text(
          'Restore the previous source links. Added chapters, downloads, bookmarks and notes stay in your library. Any pending downloads for this book will stop.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Undo'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _perform(() async {
      await widget.service.undoMigration(widget.book.id, widget.undoRevision!);
    }, apply: true);
  }

  void _back() {
    if (review == null && results == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        problem = null;
        if (review != null) {
          review = null;
        } else {
          results = null;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final plan = review;
    final found = results;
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
                        plan == null ? 'Migrate' : 'Review chapters',
                        style: type.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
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
                      ? _ReviewChapters(plan, _assign)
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
                    problem!.label(context.l10n),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: Space.sm,
                  children: [
                    TextButton(
                      onPressed: busy ? null : _back,
                      child: Text(found == null ? 'Cancel' : 'Back'),
                    ),
                    if (plan != null)
                      FilledButton(
                        onPressed: busy || plan.plan.matched == 0
                            ? null
                            : () => _perform(() async {
                                await widget.service.migrate(plan);
                              }, apply: true),
                        child: const Text('Migrate'),
                      )
                    else if (found == null && widget.sources.isNotEmpty)
                      FilledButton(
                        onPressed: busy || chosen == null
                            ? null
                            : () => _search(),
                        child: const Text('Find book'),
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
              if (widget.undoRevision != null)
                ListTile(
                  onTap: _undo,
                  leading: const Icon(Icons.undo_rounded),
                  title: const Text('Undo migration'),
                ),
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Text(
                  widget.sources.isEmpty
                      ? 'Install or enable a searchable source in Extensions first.'
                      : 'Select a source to migrate to',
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
      labelText: 'Book title',
      border: const OutlineInputBorder(),
      suffixIcon: IconButton(
        tooltip: 'Search',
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
            if (found.matches.isEmpty) const Text('No books found'),
            Wrap(
              children: [
                if (page > 1)
                  TextButton(
                    onPressed: () => _search(page - 1),
                    child: const Text('Previous'),
                  ),
                if (found.hasNext)
                  TextButton(
                    onPressed: () => _search(page + 1),
                    child: const Text('Next'),
                  ),
              ],
            ),
          ],
        );
      }
      final match = found.matches[i - 1];
      return ListTile(
        title: Text(match.book.title),
        subtitle: Text(
          match.book.author.isEmpty ? match.source.name : match.book.author,
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _pick(match),
      );
    },
  );
}
