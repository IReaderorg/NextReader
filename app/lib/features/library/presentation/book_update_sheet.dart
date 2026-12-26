import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../downloads/domain/linked_library.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';

class BookUpdateSheet extends StatefulWidget {
  const BookUpdateSheet({super.key, required this.book, required this.store});

  final Book book;
  final BookUpdatePolicyStore store;

  @override
  State<BookUpdateSheet> createState() => _BookUpdateSheetState();
}

class _BookUpdateSheetState extends State<BookUpdateSheet> {
  final _hours = TextEditingController();
  BookUpdatePolicy? _policy;
  BookUpdateMode _mode = BookUpdateMode.inherit;
  BookUpdateIssue? _issue;
  ({BookUpdateMode mode, int hours})? _draft;
  bool _saving = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(BookUpdateSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.book.id != oldWidget.book.id ||
        !identical(widget.store, oldWidget.store)) {
      _draft = null;
      _saving = false;
      _load();
    }
  }

  @override
  void dispose() {
    _hours.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _issue = null;
      _policy = null;
    });
    try {
      final policy = await widget.store.bookUpdatePolicy(widget.book.id);
      if (!mounted || request != _request) return;
      if (policy.bookId != widget.book.id) {
        throw const BookUpdateFailure(BookUpdateIssue.stale);
      }
      setState(() {
        _policy = policy;
        _setChoice(policy.mode, policy.intervalHours);
        if (_draft == (mode: policy.mode, hours: policy.intervalHours)) {
          _draft = null;
        }
      });
    } catch (error) {
      if (mounted && request == _request) _failed(error);
    }
  }

  void _setChoice(BookUpdateMode mode, int hours) {
    _mode = mode;
    _hours.text = mode == BookUpdateMode.interval ? hours.toString() : '';
    _issue = null;
  }

  void _failed(Object error) {
    final issue = error is BookUpdateFailure
        ? error.issue
        : BookUpdateIssue.storage;
    setState(() {
      _issue = issue;
      if (issue == BookUpdateIssue.stale) _policy = null;
    });
  }

  int? get _interval {
    if (_mode != BookUpdateMode.interval) return 0;
    final hours = positiveInteger(_hours.text);
    return hours != null && hours <= 8760 ? hours : null;
  }

  Future<void> _save() async {
    final policy = _policy;
    final interval = _interval;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    if (_saving ||
        policy == null ||
        interval == null ||
        (_mode == policy.mode && interval == policy.intervalHours) ||
        security?.sealed == true ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final request = _request;
    final mode = _mode;
    setState(() {
      _saving = true;
      _issue = null;
    });
    try {
      await widget.store.setBookUpdatePolicy((
        bookId: policy.bookId,
        revision: policy.revision,
        mode: mode,
        intervalHours: interval,
      ));
      if (!mounted || request != _request) return;
      if (!identical(security, SecurityScope.maybeOf(context)) ||
          security?.sealed == true ||
          security?.coverSession != session ||
          ModalRoute.of(context)?.isCurrent != true) {
        setState(() => _saving = false);
        await _load();
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted || request != _request) return;
      if (error is BookUpdateFailure &&
          error.issue == BookUpdateIssue.stale &&
          identical(security, SecurityScope.maybeOf(context)) &&
          security?.sealed != true &&
          security?.coverSession == session) {
        _draft = (mode: mode, hours: interval);
      }
      _failed(error);
    } finally {
      if (mounted && request == _request) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final policy = _policy;
    final draft = _draft;
    final interval = _interval;
    final changed =
        policy != null &&
        interval != null &&
        (_mode != policy.mode || interval != policy.intervalHours);
    final error = switch (_issue) {
      BookUpdateIssue.invalid => s.bookUpdateInvalid,
      BookUpdateIssue.stale => s.bookUpdateStale,
      BookUpdateIssue.limit || BookUpdateIssue.storage => s.bookUpdateFailed,
      null => null,
    };
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(s.bookUpdatePolicy, style: theme.textTheme.titleLarge),
        MetadataLabel(widget.book.title, maxLines: 2),
        const SizedBox(height: Space.lg),
        if (policy != null && draft != null)
          ActionTile(
            icon: Icons.restore_rounded,
            title: s.bookFlowRestoreChoice,
            subtitle: switch (draft.mode) {
              BookUpdateMode.inherit => s.bookUpdateInherit,
              BookUpdateMode.manual => s.bookUpdateManual,
              BookUpdateMode.paused => s.bookUpdatePaused,
              BookUpdateMode.interval => s.bookFlowMinimumHours(draft.hours),
            },
            onTap: _saving
                ? null
                : () => setState(() {
                    _setChoice(draft.mode, draft.hours);
                    _draft = null;
                  }),
          ),
        if (policy != null)
          RadioGroup<BookUpdateMode>(
            groupValue: _mode,
            onChanged: (mode) {
              if (_saving || mode == null) return;
              setState(() {
                _mode = mode;
                _issue = null;
                _draft = null;
              });
            },
            child: SettingsGroup(
              children: [
                for (final (mode, title, hint) in [
                  (
                    BookUpdateMode.inherit,
                    s.bookUpdateInherit,
                    s.bookFlowInheritHint,
                  ),
                  (
                    BookUpdateMode.manual,
                    s.bookUpdateManual,
                    s.bookUpdateManualHint,
                  ),
                  (
                    BookUpdateMode.paused,
                    s.bookUpdatePaused,
                    s.bookUpdatePausedHint,
                  ),
                  (
                    BookUpdateMode.interval,
                    s.bookUpdateInterval,
                    s.bookUpdateIntervalHint,
                  ),
                ])
                  RadioListTile<BookUpdateMode>(
                    value: mode,
                    enabled: !_saving,
                    title: Text(title),
                    subtitle: Text(hint),
                  ),
              ],
            ),
          ),
        if (policy != null && _mode == BookUpdateMode.interval) ...[
          const SizedBox(height: Space.md),
          TextField(
            controller: _hours,
            enabled: !_saving,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {
              _issue = null;
              _draft = null;
            }),
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: s.cloudScheduleHours,
              errorMaxLines: 4,
              errorText: _hours.text.isNotEmpty && interval == null
                  ? s.bookUpdateInvalid
                  : null,
            ),
          ),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final hours in [24, 48, 168])
                ChoiceChip(
                  label: Text(s.bookFlowMinimumHours(hours)),
                  selected: interval == hours,
                  onSelected: _saving
                      ? null
                      : (_) => setState(() {
                          _setChoice(BookUpdateMode.interval, hours);
                          _draft = null;
                        }),
                ),
            ],
          ),
        ],
        if (_saving || (policy == null && error == null))
          LinearProgressIndicator(semanticsLabel: s.loading),
        if (error != null) ...[
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ],
        const SizedBox(height: Space.lg),
        if (policy != null)
          FilledButton(
            onPressed: changed && !_saving ? _save : null,
            child: Text(s.save),
          )
        else if (error != null)
          FilledButton(onPressed: _load, child: Text(s.refresh)),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
      ],
    );
  }
}
