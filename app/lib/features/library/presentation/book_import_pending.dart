part of 'book_import_dialog.dart';

/// This view only sees original picker indices and safe display names. It
/// cannot stage a document, including when a provider has not named it yet.
class _PendingReview extends StatefulWidget {
  const _PendingReview({
    required this.progress,
    required this.remaining,
    required this.omitted,
    required this.name,
    required this.onInclude,
    required this.onNext,
  });

  final Widget? progress;
  final List<int> remaining;
  final Set<int> omitted;
  final String? Function(int) name;
  final void Function(Iterable<int>, bool) onInclude;
  final ValueChanged<int> onNext;

  @override
  State<_PendingReview> createState() => _PendingReviewState();
}

class _PendingReviewState extends State<_PendingReview> {
  final _query = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final remaining = widget.remaining;
    final included = remaining.length - widget.omitted.length;
    final text = _query.text;
    final filter = text.trim().toLowerCase();
    final matches = <({int index, String? name})>[];
    var kept = 0;
    int? next;
    for (final index in remaining) {
      final selected = !widget.omitted.contains(index);
      if (selected) next ??= index;
      final name = widget.name(index);
      final label = name ?? s.appHomeImportFile(s.formatNumber(index + 1));
      if (filter.isNotEmpty && !label.toLowerCase().contains(filter)) continue;
      matches.add((index: index, name: name));
      if (selected) kept++;
    }
    bool current() =>
        mounted &&
        text == _query.text &&
        identical(remaining, widget.remaining);
    void includeMatches(bool include) {
      if (current()) {
        widget.onInclude(matches.map((file) => file.index), include);
      }
    }

    return ListView.builder(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: matches.length + 1,
      itemBuilder: (context, position) {
        if (position > 0) {
          final file = matches[position - 1];
          return _PendingDocument(
            key: ValueKey(file.index),
            index: file.index,
            name: file.name,
            included: !widget.omitted.contains(file.index),
            onChanged: (include) {
              if (current()) widget.onInclude([file.index], include);
            },
            next: next == file.index,
            onNext: included < 2
                ? null
                : () {
                    if (!current()) return;
                    widget.onNext(file.index);
                    if (_scroll.hasClients) _scroll.jumpTo(0);
                  },
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.progress case final progress?) ...[
                progress,
                const SizedBox(height: Space.sm),
              ],
              Semantics(
                liveRegion: true,
                child: Text(
                  s.bookFlowImportRemaining(included, remaining.length),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: Space.xs),
              Text(s.bookFlowImportChoose),
              if (remaining.length > 1) ...[
                const SizedBox(height: Space.sm),
                _ImportSearch(
                  controller: _query,
                  label: s.bookFlowFindFile,
                  onChanged: () => setState(() {}),
                ),
                if (filter.isNotEmpty)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      s.bookFlowImportMatches(matches.length, included - kept),
                    ),
                  ),
                if (matches.isNotEmpty)
                  Wrap(
                    spacing: Space.sm,
                    children: [
                      TextButton(
                        onPressed: kept == matches.length
                            ? null
                            : () => includeMatches(true),
                        child: Text(s.bookFlowKeepShown),
                      ),
                      TextButton(
                        onPressed: kept == 0
                            ? null
                            : () => includeMatches(false),
                        child: Text(s.bookFlowSkipShown),
                      ),
                    ],
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ImportSearch extends StatelessWidget {
  const _ImportSearch({
    required this.controller,
    required this.label,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    textInputAction: TextInputAction.search,
    onChanged: (_) => onChanged(),
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: const Icon(Icons.search_rounded),
      suffixIcon: controller.text.isEmpty
          ? null
          : IconButton(
              tooltip: context.l10n.clearSearch,
              icon: const Icon(Icons.clear_rounded),
              onPressed: () {
                controller.clear();
                onChanged();
              },
            ),
    ),
  );
}

class _PendingDocument extends StatelessWidget {
  const _PendingDocument({
    super.key,
    required this.index,
    required this.name,
    required this.included,
    required this.onChanged,
    required this.next,
    required this.onNext,
  });

  final int index;
  final String? name;
  final bool included;
  final ValueChanged<bool> onChanged;
  final bool next;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final displayName = name;
    final file = s.appHomeImportFile(s.formatNumber(index + 1));
    return Row(
      children: [
        Expanded(
          child: CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            selected: included,
            value: included,
            title: Text(
              displayName ?? file,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: displayName == null ? null : Text(file),
            onChanged: (value) {
              if (value != null) onChanged(value);
            },
          ),
        ),
        if (included && onNext != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Space.sm),
            child: next
                ? Padding(
                    padding: const EdgeInsets.all(Space.sm),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 80),
                      child: Text(
                        s.bookFlowNextFile,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                  )
                : IconButton(
                    tooltip: s.bookFlowImportNext(file),
                    icon: const Icon(Icons.vertical_align_top_rounded),
                    onPressed: onNext,
                  ),
          ),
      ],
    );
  }
}
