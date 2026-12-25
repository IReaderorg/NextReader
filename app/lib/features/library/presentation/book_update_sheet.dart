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
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hours.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _issue = null;
      _policy = null;
    });
    try {
      final policy = await widget.store.bookUpdatePolicy(widget.book.id);
      if (!mounted) return;
      setState(() {
        _policy = policy;
        _mode = policy.mode;
        _hours.text = policy.mode == BookUpdateMode.interval
            ? policy.intervalHours.toString()
            : '';
      });
    } catch (error) {
      if (mounted) _failed(error);
    }
  }

  void _failed(Object error) {
    final issue = error is BookUpdateFailure ? error.issue : BookUpdateIssue.storage;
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
    if (_saving || policy == null || interval == null ||
        security?.sealed == true || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    setState(() {
      _saving = true;
      _issue = null;
    });
    try {
      await widget.store.setBookUpdatePolicy((
        bookId: policy.bookId,
        revision: policy.revision,
        mode: _mode,
        intervalHours: interval,
      ));
      if (!mounted) return;
      if (security?.sealed == true || security?.coverSession != session ||
          ModalRoute.of(context)?.isCurrent != true) {
        await _load();
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) _failed(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final policy = _policy;
    final interval = _interval;
    final changed = policy != null &&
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
        if (policy != null)
          RadioGroup<BookUpdateMode>(
            groupValue: _mode,
            onChanged: (mode) {
              if (_saving || mode == null) return;
              setState(() {
                _mode = mode;
                _issue = null;
              });
            },
            child: SettingsGroup(
              children: [
                for (final (mode, title, hint) in [
                  (BookUpdateMode.inherit, s.bookUpdateInherit, null),
                  (BookUpdateMode.manual, s.bookUpdateManual, s.bookUpdateManualHint),
                  (BookUpdateMode.paused, s.bookUpdatePaused, s.bookUpdatePausedHint),
                  (BookUpdateMode.interval, s.bookUpdateInterval, s.bookUpdateIntervalHint),
                ])
                  RadioListTile<BookUpdateMode>(
                    value: mode,
                    enabled: !_saving,
                    title: Text(title),
                    subtitle: hint == null ? null : Text(hint),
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
            onChanged: (_) => setState(() => _issue = null),
            decoration: InputDecoration(
              labelText: s.cloudScheduleHours,
              errorText: _hours.text.isNotEmpty && interval == null
                  ? s.bookUpdateInvalid
                  : null,
            ),
          ),
        ],
        if (_saving || (policy == null && error == null))
          LinearProgressIndicator(semanticsLabel: s.loading),
        if (error != null) ...[
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: Text(error, style: TextStyle(color: theme.colorScheme.error)),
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
