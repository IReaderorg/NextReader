part of 'migration_dialog.dart';

class _EditionComparison extends StatelessWidget {
  const _EditionComparison({
    required this.book,
    required this.origin,
    required this.target,
  });

  final Book book;
  final MigrationOrigin origin;
  final BookMatch target;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final source = origin.sourceId ?? book.sourceId ?? origin.legacySourceId;
    final current = Uri.tryParse(origin.bookUrl ?? '');
    Widget heading(String label) => Semantics(
      header: true,
      child: Text(
        label,
        style: type.labelLarge?.copyWith(color: theme.colorScheme.primary),
      ),
    );
    Widget location(Uri url) => Text(
      '${url.origin}${url.path}',
      textDirection: TextDirection.ltr,
      style: type.bodySmall,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading(s.bookFlowCurrentEdition),
        Text(book.title, style: type.titleMedium),
        if (book.author.isNotEmpty) Text(book.author),
        if (source != null && source.isNotEmpty)
          Text(source, textDirection: TextDirection.ltr, style: type.bodySmall),
        if (current != null &&
            (current.scheme == 'https' || current.scheme == 'http') &&
            current.host.isNotEmpty)
          location(current),
        const SizedBox(height: Space.md),
        heading(s.bookFlowTargetEdition),
        Text(target.book.title, style: type.titleMedium),
        if (target.book.author.isNotEmpty) Text(target.book.author),
        Text(target.source.name),
        location(target.book.url),
      ],
    );
  }
}

class _ReviewChapters extends StatelessWidget {
  const _ReviewChapters({
    required this.review,
    required this.book,
    required this.origin,
    required this.onChoose,
  });
  final MigrationReview review;
  final Book book;
  final MigrationOrigin origin;
  final ValueChanged<MigrationRow> onChoose;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final plan = review.plan;
    final type = Theme.of(context).textTheme;
    return ListView.builder(
      itemCount: plan.rows.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _EditionComparison(
                  book: book,
                  origin: origin,
                  target: (source: review.source, book: review.details.book),
                ),
                const SizedBox(height: Space.md),
                Text(
                  s.migrationSummary(
                    plan.matched,
                    plan.unmatched,
                    plan.append.length,
                  ),
                  style: type.labelLarge,
                ),
                const SizedBox(height: Space.sm),
                Text(s.migrationDetails, style: type.bodySmall),
                if (plan.matched == 0) ...[
                  const SizedBox(height: Space.sm),
                  Text(
                    SourceIssue.migrationMatch.label(s),
                    style: type.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          );
        }
        final row = plan.rows[i - 1];
        final target = row.targetIndex;
        final details = [
          if (row.available) s.offline,
          if (row.wasRead) s.read,
          if (row.bookmarked) s.bookmarked,
          if (row.notes > 0) s.migrationNotes(row.notes),
        ];
        final match = target == null
            ? s.migrationUnmatched
            : s.migrationMatched(
                s.healthChapterTitle(target + 1, review.details.chapters[target].title),
              );
        return ListTile(
          key: ValueKey(row.index),
          title: Text(s.healthChapterTitle(row.index + 1, row.title)),
          subtitle: Text(
            [match, if (details.isNotEmpty) details.join(' · ')].join('\n'),
          ),
          trailing: Icon(target == null ? Icons.link_off : Icons.link),
          onTap: () => onChoose(row),
        );
      },
    );
  }
}

class _MatchPicker extends StatefulWidget {
  const _MatchPicker(this.review, this.row);
  final MigrationReview review;
  final MigrationRow row;

  @override
  State<_MatchPicker> createState() => _MatchPickerState();
}

class _MatchPickerState extends State<_MatchPicker> {
  String filter = '';
  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final manual = widget.review.choices.containsKey(widget.row.index);
    final assigned = {
      for (final entry in widget.review.choices.entries)
        if (entry.key != widget.row.index && entry.value != null) entry.value!,
    };
    final rows = widget.review.details.chapters.indexed
        .where((e) => e.$2.title.toLowerCase().contains(filter))
        .toList();
    return ListView.builder(
      shrinkWrap: true,
      itemCount: rows.length + 3,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.bookFlowCurrentEdition),
                Text(
                  s.healthChapterTitle(widget.row.index + 1, widget.row.title),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: Space.md),
                Text(s.bookFlowTargetEdition),
                Text(widget.review.source.name),
                const SizedBox(height: Space.sm),
                TextField(
                  decoration: InputDecoration(
                    labelText: s.searchChapters,
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (text) =>
                      setState(() => filter = text.trim().toLowerCase()),
                ),
              ],
            ),
          );
        }
        if (i == 1) {
          return ListTile(
            leading: const Icon(Icons.auto_fix_high),
            selected: !manual,
            title: Text(s.migrationAutomatic),
            subtitle: widget.row.targetIndex == null || manual
                ? null
                : Text(
                    s.healthChapterTitle(
                      widget.row.targetIndex! + 1,
                      widget.review.details.chapters[widget.row.targetIndex!].title,
                    ),
                  ),
            onTap: () => Navigator.pop(context, -2),
          );
        }
        if (i == 2) {
          return ListTile(
            leading: const Icon(Icons.link_off),
            selected: manual && widget.row.targetIndex == null,
            title: Text(s.migrationKeep),
            onTap: () => Navigator.pop(context, -1),
          );
        }
        final (index, chapter) = rows[i - 3];
        return ListTile(
          selected: manual && index == widget.row.targetIndex,
          trailing: index == widget.row.targetIndex
              ? const Icon(Icons.link_rounded)
              : null,
          title: Text(chapter.title),
          leading: Text(s.formatNumber(index + 1)),
          enabled: !assigned.contains(index),
          subtitle: assigned.contains(index) ? Text(s.migrationAssigned) : null,
          onTap: () => Navigator.pop(context, index),
        );
      },
    );
  }
}
