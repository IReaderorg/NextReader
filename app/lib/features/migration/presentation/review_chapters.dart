part of 'migration_dialog.dart';

class _ReviewChapters extends StatelessWidget {
  const _ReviewChapters(this.review, this.onChoose);
  final MigrationReview review;
  final ValueChanged<MigrationRow> onChoose;

  @override
  Widget build(BuildContext context) {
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
                Text(review.details.book.title, style: type.titleMedium),
                Text(review.source.name, style: type.bodySmall),
                const SizedBox(height: Space.md),
                Text(
                  '${plan.matched} matched · ${plan.unmatched} unmatched · ${plan.append.length} new',
                  style: type.labelLarge,
                ),
                const SizedBox(height: Space.sm),
                Text(
                  'Tap a chapter to change its match. Unmatched chapters keep their local text, notes and progress. Pending downloads for this book will stop.',
                  style: type.bodySmall,
                ),
              ],
            ),
          );
        }
        final row = plan.rows[i - 1];
        final target = row.targetIndex;
        final details = [
          if (row.available) 'Offline',
          if (row.wasRead) 'Read',
          if (row.bookmarked) 'Bookmarked',
          if (row.notes > 0)
            '${row.notes} ${row.notes == 1 ? 'note' : 'notes'}',
        ];
        final match = target == null
            ? 'No match'
            : '→ ${review.details.chapters[target].title}';
        return ListTile(
          title: Text(row.title),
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
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Find chapter',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (text) =>
                  setState(() => filter = text.trim().toLowerCase()),
            ),
          );
        }
        if (i == 1) {
          return ListTile(
            leading: const Icon(Icons.auto_fix_high),
            title: const Text('Automatic match'),
            onTap: () => Navigator.pop(context, -2),
          );
        }
        if (i == 2) {
          return ListTile(
            leading: const Icon(Icons.link_off),
            title: const Text('Keep unmatched'),
            onTap: () => Navigator.pop(context, -1),
          );
        }
        final (index, chapter) = rows[i - 3];
        return ListTile(
          selected: index == widget.row.targetIndex,
          title: Text(chapter.title),
          leading: Text('${index + 1}'),
          enabled: !assigned.contains(index),
          subtitle: assigned.contains(index)
              ? const Text('Already assigned')
              : null,
          onTap: () => Navigator.pop(context, index),
        );
      },
    );
  }
}
