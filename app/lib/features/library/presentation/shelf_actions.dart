import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_queries.dart';

part 'shelf_filing_comparison.dart';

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
    this.matchingCount,
    this.canOrganize = false,
    this.archived = false,
  });
  final ValueChanged<ShelfAction>? onAction;
  final int? matchingCount;
  final bool canDownload, canOrganize, archived;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final count = matchingCount;
    final hint = count == null ? null : s.bookFlowShelfMatches(count);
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
            if (hint != null)
              SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                  child: Tooltip(
                    message: hint,
                    excludeFromSemantics: true,
                    child: Text(
                      hint,
                      textAlign: TextAlign.center,
                      maxLines: MediaQuery.sizeOf(context).height < 480 ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ),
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

Future<bool> editShelfCategories(
  BuildContext context,
  ShelfFilingReview review,
  Set<int> selected, {
  required bool Function() current,
  required Future<ShelfFilingReview> Function() refresh,
  required Future<void> Function(ShelfCategoryEdits edits, String revision)
  save,
}) async {
  final security = SecurityScope.maybeOf(context);
  if (security?.sealed == true || selected.isEmpty) return false;
  return await sheet<bool>(
        context,
        _ShelfCategorySheet(
          review: review,
          selected: selected,
          current: current,
          refresh: refresh,
          save: save,
          security: security,
          session: security?.coverSession,
        ),
        enableDrag: false,
      ) ??
      false;
}

enum _FilingIssue { save, stale, refresh, expired }

class _ShelfCategorySheet extends StatefulWidget {
  const _ShelfCategorySheet({
    required this.review,
    required this.selected,
    required this.current,
    required this.refresh,
    required this.save,
    required this.security,
    required this.session,
  });

  final ShelfFilingReview review;
  final Set<int> selected;
  final bool Function() current;
  final Future<ShelfFilingReview> Function() refresh;
  final Future<void> Function(ShelfCategoryEdits edits, String revision) save;
  final SecurityController? security;
  final int? session;

  @override
  State<_ShelfCategorySheet> createState() => _ShelfCategorySheetState();
}

class _ShelfCategorySheetState extends State<_ShelfCategorySheet> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  late ShelfFilingReview _review = widget.review;
  late ShelfCategoryEdits _edits;
  late List<Collection> _groups;
  List<String>? _names;
  final _pending = <Collection, bool?>{};
  final _confirmed = <int>{};
  Map<Collection, ({int before, int? now})>? _comparison;
  _FilingIssue? _issue;
  bool _busy = false;
  ModalRoute<dynamic>? _discardDialog;
  List<Collection>? _filtered;
  bool _pendingOnly = false;
  double _listOffset = 0;
  bool _leaving = false;

  bool get _active =>
      mounted && !_leaving && !_busy && ModalRoute.isCurrentOf(context) == true;

  bool get _needsRefresh =>
      _issue == _FilingIssue.stale || _issue == _FilingIssue.refresh;

  bool get _locked => _busy || _needsRefresh || _issue == _FilingIssue.expired;

  bool get _canApply {
    if (_locked || !_edits.changed) return false;
    if (_comparison != null) {
      return _pending.isNotEmpty && _confirmed.length == _pending.length;
    }
    if (_pendingOnly || _filtered == null) return true;
    final term = _query.text.trim().toLowerCase();
    return _pending.keys.every(
      (group) => group.name.toLowerCase().contains(term),
    );
  }

  @override
  void initState() {
    super.initState();
    _startDraft();
  }

  void _startDraft() {
    _groups = _review.memberships.keys.toList(growable: false);
    _names = null;
    _edits = ShelfCategoryEdits(widget.selected, {
      for (final entry in _review.memberships.entries)
        entry.key.id: entry.value,
    });
  }

  @override
  void dispose() {
    final dialog = _discardDialog;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search(String text) {
    if (_locked || _comparison != null) return;
    final term = text.trim().toLowerCase();
    final names = term.isEmpty
        ? const <String>[]
        : (_names ??= [for (final group in _groups) group.name.toLowerCase()]);
    setState(() {
      _pendingOnly = false;
      _filtered = term.isEmpty
          ? null
          : [
              for (var i = 0; i < _groups.length; i++)
                if (names[i].contains(term)) _groups[i],
            ];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _showPending(bool value) {
    if (!_active ||
        _locked ||
        _comparison != null ||
        value == _pendingOnly ||
        (value && _pending.isEmpty) ||
        !_current()) {
      return;
    }
    if (value) {
      _listOffset = _scroll.hasClients ? _scroll.offset : 0;
      FocusScope.of(context).unfocus();
    }
    setState(() => _pendingOnly = value);
    if (value) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      return;
    }
    // The short review still owns the scroll extent until the list lays out.
    final filtered = _filtered;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active ||
          _locked ||
          _pendingOnly ||
          _comparison != null ||
          !identical(filtered, _filtered) ||
          !_scroll.hasClients) {
        return;
      }
      final position = _scroll.position;
      if (!position.hasContentDimensions) return;
      _scroll.jumpTo(
        _listOffset.clamp(0.0, position.maxScrollExtent).toDouble(),
      );
    });
  }

  void _toggle(Collection group) {
    if (!_active || _locked || _comparison != null || group.id <= 0) return;
    setState(() {
      _issue = null;
      // The domain edit owns the mixed → all → none → mixed cycle.
      final before = _pending.putIfAbsent(group, () => _edits.value(group.id));
      _edits.toggle(group.id);
      if (before == _edits.value(group.id)) _pending.remove(group);
    });
    if (_pendingOnly && _pending.isEmpty) _showPending(false);
  }

  Future<void> _cancel() async {
    if (!_active) return;
    _leaving = true;
    if (_edits.changed) {
      final s = context.l10n;
      final discard = await confirmReaderAction(
        context,
        s.providerDiscard,
        s.bookFlowDiscardCategories,
        action: s.bookFlowDiscardDraft,
        onRoute: (route) => _discardDialog = route,
      );
      _discardDialog = null;
      if (!mounted) return;
      if (!discard || ModalRoute.isCurrentOf(context) != true) {
        _leaving = false;
        return;
      }
    }
    Navigator.pop(context);
  }

  void _report(_FilingIssue issue) {
    if (!mounted || _leaving) return;
    setState(() {
      _issue = issue;
      _busy = false;
      if (_needsRefresh) _confirmed.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  bool _current() {
    if (!mounted || _leaving) return false;
    if (widget.security?.sealed != true &&
        widget.session == widget.security?.coverSession &&
        widget.current()) {
      return true;
    }
    _report(_FilingIssue.expired);
    return false;
  }

  Future<void> _refresh() async {
    if (!_active || !_needsRefresh || !_current()) return;
    setState(() => _busy = true);
    try {
      final next = await widget.refresh();
      if (!_current()) return;
      final byId = <int, MapEntry<Collection, int>?>{};
      for (final entry in next.memberships.entries) {
        final id = entry.key.id;
        // A duplicate or system ID cannot identify a user category.
        byId[id] =
            id > 0 &&
                !byId.containsKey(id) &&
                entry.value >= 0 &&
                entry.value <= widget.selected.length
            ? entry
            : null;
      }
      final diff = <Collection, ({int before, int? now})>{};
      for (final group in _pending.keys) {
        final saved = byId[group.id];
        final before = _comparison?[group]?.now ?? _review.memberships[group]!;
        diff[group] = (
          before: before,
          now: saved != null && saved.key.name == group.name
              ? saved.value
              : null,
        );
      }
      setState(() {
        _review = next;
        _comparison = diff;
        _pendingOnly = true;
        _confirmed.clear();
        _issue = null;
        _busy = false;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (_) {
      if (_current()) _report(_FilingIssue.refresh);
    }
  }

  void _undo(Collection group) {
    if (!_active || _locked || !_pending.containsKey(group)) return;
    setState(() {
      _confirmed.remove(group.id);
      final baseline = _pending.remove(group);
      // Return the domain edit to its original state, including mixed
      // membership. No other category is replayed onto the new snapshot.
      _edits.toggle(group.id);
      if (_edits.value(group.id) != baseline) _edits.toggle(group.id);
      _issue = null;
      if (_pending.isEmpty) {
        _comparison = null;
        _pendingOnly = false;
        _startDraft();
      }
    });
    if (_pending.isEmpty) _search(_query.text);
  }

  Future<void> _apply() async {
    if (!_active || !_canApply || !_current()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      await widget.save(_edits, _review.revision);
      if (!mounted || _leaving) return;
      _leaving = true;
      final route = ModalRoute.of<bool>(context);
      if (route?.isCurrent == true) {
        Navigator.pop(context, true);
      } else if (route != null && route.isActive) {
        route.navigator?.removeRoute(route, true);
      }
    } on StaleShelf {
      if (_current()) _report(_FilingIssue.stale);
    } catch (_) {
      if (_current()) _report(_FilingIssue.save);
    }
  }

  @override
  Widget build(BuildContext context) {
    final security = SecurityScope.maybeOf(context);
    if (!identical(widget.security, security) ||
        security?.sealed == true ||
        widget.session != security?.coverSession) {
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    }
    final s = context.l10n;
    final message = switch (_issue) {
      _FilingIssue.save => s.bookFlowFilingRetry,
      _FilingIssue.stale => s.bookFlowFilingRefresh,
      _FilingIssue.refresh => s.bookFlowFilingRefreshFailed,
      _FilingIssue.expired => s.bookFlowFilingExpired,
      null => _comparison != null ? s.bookFlowFilingReconfirm : null,
    };
    final groups = _pendingOnly
        ? _pending.keys.toList(growable: false)
        : _filtered ?? _groups;
    final actions = Wrap(
      spacing: Space.sm,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_pending.isNotEmpty && _comparison == null)
          FilterChip(
            selected: _pendingOnly,
            label: Text(s.bookFlowPendingCategories(_pending.length)),
            onSelected: _locked ? null : _showPending,
          ),
        TextButton(onPressed: _busy ? null : _cancel, child: Text(s.cancel)),
        if (_needsRefresh)
          FilledButton(
            onPressed: _busy ? null : _refresh,
            child: Text(_issue == _FilingIssue.refresh ? s.retry : s.refresh),
          )
        else if (_issue != _FilingIssue.expired)
          FilledButton(
            onPressed: _canApply ? _apply : null,
            child: Text(_issue == _FilingIssue.save ? s.retry : s.apply),
          ),
      ],
    );
    return PopScope<bool>(
      canPop: !_busy && !_edits.changed,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_pendingOnly && _comparison == null && !_locked) {
          _showPending(false);
        } else {
          _cancel();
        }
      },
      child: Padding(
        padding: Space.sheet,
        child: LayoutBuilder(
          builder: (context, box) {
            final pinActions =
                box.maxHeight >=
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
                              .selectedRowCountTitle(widget.selected.length),
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                      if (message != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            message,
                            style: _issue == null
                                ? null
                                : TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                          ),
                        ),
                      if ((_groups.length > 6 || _query.text.isNotEmpty) &&
                          !_pendingOnly)
                        TextField(
                          controller: _query,
                          enabled: !_locked,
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
                final value = _edits.value(group.id);
                final comparison = _comparison;
                final diff = comparison?[group];
                if (diff != null) {
                  final include = value!;
                  return _FilingComparison(
                    key: ValueKey(group.id),
                    category: group,
                    before: diff.before,
                    now: diff.now,
                    total: widget.selected.length,
                    include: include,
                    confirmed: _confirmed.contains(group.id),
                    busy: _locked,
                    onConfirm: (checked) {
                      if (!_active ||
                          _locked ||
                          !identical(comparison, _comparison) ||
                          !_pending.containsKey(group) ||
                          diff.now == null ||
                          diff.now == (include ? widget.selected.length : 0)) {
                        return;
                      }
                      setState(() {
                        if (checked) {
                          _confirmed.add(group.id);
                        } else {
                          _confirmed.remove(group.id);
                        }
                      });
                    },
                    onUndo: () {
                      if (identical(comparison, _comparison)) _undo(group);
                    },
                  );
                }
                return CheckboxListTile(
                  key: ValueKey(group.id),
                  title: MetadataLabel(group.name, maxLines: 2),
                  subtitle: value == null
                      ? Text(
                          s.bookFlowMixedCategory(
                            _review.memberships[group]!,
                            widget.selected.length,
                          ),
                        )
                      : null,
                  value: value,
                  selected: _pending.containsKey(group),
                  tristate: true,
                  onChanged: _locked || group.id <= 0
                      ? null
                      : (_) => _toggle(group),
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
