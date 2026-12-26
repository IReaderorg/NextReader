import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';

enum ShelfAction {
  categories,
  download,
  downloadUnread,
  read,
  unread,
  archive,
  unarchive,
  pin,
  unpin,
  remove,
}

class ShelfActionBar extends StatelessWidget {
  const ShelfActionBar({
    super.key,
    required this.onAction,
    required this.canDownload,
    this.canOrganize = false,
    this.archived = false,
  });
  final ValueChanged<ShelfAction>? onAction;
  final bool canDownload, canOrganize, archived;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    Widget action(ShelfAction item, IconData icon, String label) => IconButton(
      tooltip: label,
      icon: Icon(icon),
      onPressed: onAction == null ? null : () => onAction!(item),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Wrap(
          alignment: WrapAlignment.spaceEvenly,
          children: [
            action(
              ShelfAction.categories,
              Icons.label_outline_rounded,
              s.changeCategory,
            ),
            if (canDownload) ...[
              action(ShelfAction.download, Icons.download_outlined, s.download),
              action(
                ShelfAction.downloadUnread,
                Icons.download_for_offline_outlined,
                s.downloadUnread,
              ),
            ],
            action(ShelfAction.read, Icons.done_all_rounded, s.markAsRead),
            action(
              ShelfAction.unread,
              Icons.remove_done_rounded,
              s.markAsUnread,
            ),
            if (canOrganize) ...[
              if (archived)
                action(
                  ShelfAction.unarchive,
                  Icons.unarchive_outlined,
                  s.organizeUnarchive,
                )
              else
                action(
                  ShelfAction.archive,
                  Icons.archive_outlined,
                  s.organizeArchive,
                ),
              action(ShelfAction.pin, Icons.push_pin_rounded, s.organizePin),
              action(
                ShelfAction.unpin,
                Icons.push_pin_outlined,
                s.organizeUnpin,
              ),
            ],
            action(
              ShelfAction.remove,
              Icons.remove_circle_outline_rounded,
              s.remove,
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> confirmUnfile(BuildContext context, int count) async {
  final strings = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(strings.shelfUnfile),
          content: Text(strings.shelfUnfileDetails(count)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.remove),
            ),
          ],
        ),
      ) ??
      false;
}

Future<ShelfCategoryEdits?> editShelfCategories(
  BuildContext context,
  Map<Collection, int> memberships,
  Set<int> selected,
) => sheet<ShelfCategoryEdits>(
  context,
  _ShelfCategorySheet(
    memberships: memberships,
    selectedCount: selected.length,
    edits: ShelfCategoryEdits(selected, {
      for (final entry in memberships.entries) entry.key.id: entry.value,
    }),
  ),
  enableDrag: false,
);

class _ShelfCategorySheet extends StatefulWidget {
  const _ShelfCategorySheet({
    required this.memberships,
    required this.selectedCount,
    required this.edits,
  });

  final Map<Collection, int> memberships;
  final int selectedCount;
  final ShelfCategoryEdits edits;

  @override
  State<_ShelfCategorySheet> createState() => _ShelfCategorySheetState();
}

class _ShelfCategorySheetState extends State<_ShelfCategorySheet> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  late final _groups = widget.memberships.keys.toList(growable: false);
  late final _names = [for (final group in _groups) group.name.toLowerCase()];
  final _pending = <Collection, bool?>{};
  List<Collection>? _filtered;
  bool _pendingOnly = false;
  bool _leaving = false;

  bool get _active =>
      mounted && !_leaving && ModalRoute.isCurrentOf(context) == true;

  bool get _canApply {
    if (!widget.edits.changed) return false;
    if (_pendingOnly || _filtered == null) return true;
    final term = _query.text.trim().toLowerCase();
    return _pending.keys.every((group) => group.name.toLowerCase().contains(term));
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search(String text) {
    final term = text.trim().toLowerCase();
    setState(() {
      _pendingOnly = false;
      _filtered = term.isEmpty
          ? null
          : [
              for (var i = 0; i < _groups.length; i++)
                if (_names[i].contains(term)) _groups[i],
            ];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _toggle(Collection group) {
    if (!_active) return;
    setState(() {
      // The domain edit owns the mixed → all → none → mixed cycle.
      final before = _pending.putIfAbsent(
        group,
        () => widget.edits.value(group.id),
      );
      widget.edits.toggle(group.id);
      if (before == widget.edits.value(group.id)) _pending.remove(group);
      if (_pending.isEmpty) _pendingOnly = false;
    });
  }

  Future<void> _cancel() async {
    if (!_active) return;
    _leaving = true;
    if (widget.edits.changed) {
      final s = context.l10n;
      final discard = await confirmReaderAction(
        context,
        s.providerDiscard,
        s.bookFlowDiscardCategories,
        action: s.bookFlowDiscardDraft,
      );
      if (!mounted) return;
      if (!discard || ModalRoute.isCurrentOf(context) != true) {
        _leaving = false;
        return;
      }
    }
    Navigator.pop(context);
  }

  void _apply() {
    if (!_active || !_canApply) return;
    _leaving = true;
    Navigator.pop(context, widget.edits);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final groups = _pendingOnly
        ? _pending.keys.toList(growable: false)
        : _filtered ?? _groups;
    final actions = Wrap(
      spacing: Space.sm,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_pending.isNotEmpty)
          FilterChip(
            selected: _pendingOnly,
            label: Text(s.bookFlowPendingCategories(_pending.length)),
            onSelected: (value) {
              if (!_active) return;
              FocusScope.of(context).unfocus();
              setState(() => _pendingOnly = value);
              if (_scroll.hasClients) _scroll.jumpTo(0);
            },
          ),
        TextButton(onPressed: _cancel, child: Text(s.cancel)),
        FilledButton(
          onPressed: _canApply ? _apply : null,
          child: Text(s.apply),
        ),
      ],
    );
    return PopScope<ShelfCategoryEdits>(
      canPop: !widget.edits.changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _cancel();
      },
      child: Padding(
        padding: Space.sheet,
        child: LayoutBuilder(
          builder: (context, box) {
            final pinActions = box.maxHeight >=
                MediaQuery.textScalerOf(context).scale(16) * 15;
            final list = ListView.builder(
              controller: _scroll,
              shrinkWrap: true,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: groups.length + (pinActions ? 1 : 2),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        title: Text(
                          s.editCategory,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        subtitle: Text(
                          MaterialLocalizations.of(context)
                              .selectedRowCountTitle(widget.selectedCount),
                        ),
                      ),
                      if (_groups.length > 6 && !_pendingOnly)
                        TextField(
                          controller: _query,
                          onChanged: _search,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            labelText: s.categorySearch,
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _query.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: s.clearSearch,
                                    icon: const Icon(Icons.clear_rounded),
                                    onPressed: () {
                                      _query.clear();
                                      _search('');
                                    },
                                  ),
                          ),
                        ),
                      if (groups.isEmpty)
                        Semantics(
                          liveRegion: true,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Text(s.noResultsFound),
                          ),
                        ),
                    ],
                  );
                }
                if (index > groups.length) return actions;
                final group = groups[index - 1];
                final value = widget.edits.value(group.id);
                return CheckboxListTile(
                  key: ValueKey(group.id),
                  title: MetadataLabel(group.name, maxLines: 2),
                  subtitle: value == null
                      ? Text(s.bookFlowMixedCategory(
                          widget.memberships[group]!,
                          widget.selectedCount,
                        ))
                      : null,
                  value: value,
                  selected: _pending.containsKey(group),
                  tristate: true,
                  onChanged: (_) => _toggle(group),
                );
              },
            );
            if (!pinActions) return list;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: list),
                const Divider(),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }
}

Future<Collection?> chooseUpdateCategory(
  BuildContext context,
  Iterable<Collection> categories,
) => sheet<Collection>(
  context,
  Builder(
    builder: (context) => ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          context.l10n.updateCategory,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: Space.md),
        for (final category in categories)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: MetadataLabel(category.name, maxLines: 2),
            onTap: () => Navigator.pop(context, category),
          ),
      ],
    ),
  ),
);
