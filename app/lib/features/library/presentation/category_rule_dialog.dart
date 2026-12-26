part of 'collections_sheet.dart';

enum _Edit { saved, removed }

class _AutoRuleDialog extends StatefulWidget {
  const _AutoRuleDialog({
    required this.category,
    required this.existing,
    required this.store,
    required this.current,
  });
  final Collection category;
  final CategoryAutoRule? existing;
  final CategoryRulesStore store;
  final bool Function() current;

  @override
  State<_AutoRuleDialog> createState() => _AutoRuleDialogState();
}

class _AutoRuleDialogState extends State<_AutoRuleDialog> {
  late CategoryAutoRule? _base = widget.existing;
  late CategoryRuleKind _kind =
      widget.existing?.kind ?? CategoryRuleKind.titleContains;
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  final _drafts = <CategoryRuleKind, TextEditingValue>{};
  late bool _enabled = widget.existing?.enabled ?? true;
  bool _busy = false;
  _Message? _error;
  bool _invalidInput = false;
  bool _conflict = false;
  bool _discarding = false;
  _Edit? _retry;

  bool get _dirty {
    final initial = _base;
    if (_kind != (initial?.kind ?? CategoryRuleKind.titleContains) ||
        _enabled != (initial?.enabled ?? true) ||
        _value.text != (initial?.value ?? '')) {
      return true;
    }
    return _drafts.entries.any(
      (entry) =>
          entry.key != _kind &&
          entry.value.text.isNotEmpty &&
          (entry.key != initial?.kind || entry.value.text != initial?.value),
    );
  }

  void _edited() {
    _discarding = false;
    _retry = null;
    _invalidInput = false;
    if (!_conflict) _error = null;
  }

  void _dismiss({bool discard = false}) {
    if (_busy || !widget.current() || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (!discard && _dirty) {
      FocusScope.of(context).unfocus();
      setState(() => _discarding = true);
      return;
    }
    Navigator.pop(context);
  }

  Future<void> _reloadRule() async {
    final existing = _base;
    if (existing == null ||
        !_conflict ||
        _busy ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => _busy = true);
    try {
      final overview = await widget.store.overview();
      if (!mounted || !widget.current()) return;
      final latest = overview.rules
          .where(
            (rule) =>
                rule.id == existing.id &&
                rule.categoryId == existing.categoryId,
          )
          .firstOrNull;
      setState(() {
        _busy = false;
        if (latest == null) {
          _error = (s) => s.bookFlowRuleMissing;
          return;
        }
        // Keep every input, including inactive condition drafts. The user
        // must explicitly save or remove after seeing the new revision.
        _base = latest;
        _conflict = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted || !widget.current()) return;
      setState(() {
        _busy = false;
        _error = (s) => s.categoryRuleLoadFailed;
      });
    }
  }

  void _select(CategoryRuleKind kind) {
    if (_busy || kind == _kind) return;
    setState(() {
      _drafts[_kind] = _value.value;
      _kind = kind;
      _value.value = _drafts[kind] ?? TextEditingValue.empty;
      _edited();
    });
  }

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _commit(_Edit edit) async {
    if (_busy ||
        _conflict ||
        _discarding ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _busy = true;
      _retry = null;
      _error = null;
      _invalidInput = false;
    });
    final current = _base;
    try {
      if (edit == _Edit.removed && current != null) {
        await widget.store.deleteRule(current);
      } else {
        await widget.store.saveRule(
          CategoryAutoRule(
            categoryId: widget.category.id,
            id: current?.id ?? '',
            updatedAtMs: current?.updatedAtMs ?? 0,
            kind: _kind,
            value: _value.text,
            enabled: _enabled,
          ),
        );
      }
      if (!mounted || !widget.current()) return;
      final route = ModalRoute.of(context);
      if (route?.isCurrent == true) {
        Navigator.pop(context, edit);
      } else if (route != null && route.isActive) {
        route.navigator?.removeRoute(route, edit);
      }
    } catch (error) {
      if (!mounted || !widget.current()) return;
      setState(() {
        _busy = false;
        _invalidInput =
            error is CategoryRuleFailure &&
            (error.issue == CategoryRuleIssue.keyword ||
                error.issue == CategoryRuleIssue.threshold ||
                error.issue == CategoryRuleIssue.value);
        _conflict =
            error is CategoryRuleFailure &&
            error.issue == CategoryRuleIssue.conflict;
        if (error is! CategoryRuleFailure) _retry = edit;
        _error = _conflict
            ? (s) => current == null
                  ? s.bookFlowRuleMissing
                  : s.bookFlowRuleConflict
            : error is CategoryRuleFailure
            ? error.issue.message
            : (s) => edit == _Edit.removed
                  ? s.categoryRuleRemoveFailed
                  : s.categoryRuleSaveFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final label = switch (_kind) {
      CategoryRuleKind.titleContains => strings.categoryRuleTitleKeyword,
      CategoryRuleKind.authorContains => strings.categoryRuleAuthorKeyword,
      CategoryRuleKind.minChapters => strings.categoryRuleMinimum,
      _ => null,
    };
    final type = Theme.of(context).textTheme;
    return PopScope<_Edit>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy) _dismiss();
      },
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(
          horizontal: Space.page,
          vertical: Space.lg,
        ),
        title: Semantics(
          liveRegion: _discarding,
          child: Text(
            _discarding
                ? strings.bookFlowRuleDiscard
                : strings.categoryRuleForCategory(widget.category.name),
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_base case final saved?) ...[
              Semantics(
                header: true,
                child: Text(
                  strings.bookFlowRuleCurrent,
                  style: type.labelLarge,
                ),
              ),
              Semantics(liveRegion: true, child: Text(saved.summary(strings))),
              const Divider(height: Space.section),
              Semantics(
                header: true,
                child: Text(strings.bookFlowRuleDraft, style: type.labelLarge),
              ),
            ],
            Wrap(
              spacing: Space.xs,
              runSpacing: Space.xs,
              children: [
                for (final option in CategoryRuleKind.values)
                  ChoiceChip(
                    label: Text(option.label(strings)),
                    selected: _kind == option,
                    onSelected: _busy ? null : (_) => _select(option),
                  ),
              ],
            ),
            if (label != null) ...[
              const SizedBox(height: Space.md),
              TextField(
                controller: _value,
                readOnly: _busy,
                keyboardType: _kind == CategoryRuleKind.minChapters
                    ? TextInputType.number
                    : TextInputType.text,
                decoration: InputDecoration(
                  labelText: label,
                  errorText: _invalidInput ? _error?.call(strings) : null,
                  errorMaxLines: 4,
                ),
                onChanged: (_) => setState(_edited),
                onSubmitted: (_) => _commit(_Edit.saved),
              ),
            ],
            if (widget.existing != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(strings.categoryRuleEnabled),
                value: _enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _enabled = value;
                        _edited();
                      }),
              ),
            if ((!_invalidInput || label == null) && _error != null) ...[
              const SizedBox(height: Space.sm),
              Semantics(
                liveRegion: true,
                child: Text(
                  _error!(strings),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
        actions: _discarding
            ? [
                TextButton(
                  onPressed: () => setState(() => _discarding = false),
                  child: Text(strings.cancel),
                ),
                FilledButton(
                  onPressed: () => _dismiss(discard: true),
                  child: Text(strings.bookFlowDiscardDraft),
                ),
              ]
            : [
                if (widget.existing != null && !_conflict)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _commit(_Edit.removed),
                    icon: _retry == _Edit.removed
                        ? Tooltip(
                            message: strings.retry,
                            child: const Icon(Icons.refresh),
                          )
                        : const Icon(Icons.delete_outline),
                    label: Text(strings.categoryRuleRemove),
                  ),
                TextButton(
                  onPressed: _busy ? null : _dismiss,
                  child: Text(strings.cancel),
                ),
                if (_conflict && _base != null)
                  FilledButton(
                    onPressed: _busy ? null : _reloadRule,
                    child: Text(strings.bookFlowRuleReload),
                  )
                else if (!_conflict)
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _commit(_Edit.saved),
                    icon: _retry == _Edit.saved
                        ? Tooltip(
                            message: strings.retry,
                            child: const Icon(Icons.refresh),
                          )
                        : const Icon(Icons.check),
                    label: Text(strings.categoryRuleSave),
                  ),
              ],
      ),
    );
  }
}
