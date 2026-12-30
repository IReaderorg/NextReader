import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart' show MetadataLabel;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import 'shared.dart';
import 'source_recovery.dart';

typedef BrowseSelection = ({SourceOrder? order, Map<String, String> filters});

String sourceOrderTitle(SourceOrder order, AppStrings strings) =>
    switch ((order.id, order.label.toLowerCase())) {
      ('latest', 'latest') => strings.latest,
      ('popular', 'popular') => strings.popularBook,
      _ => order.label,
    };

/// Choices are a local draft until Apply. The source remains responsible for
/// interpreting each selection and returning the books in its own order.
class BrowseFilterSheet extends StatefulWidget {
  const BrowseFilterSheet({
    super.key,
    required this.source,
    required this.catalog,
    required this.selection,
    required this.changes,
    required this.authorized,
    this.registry,
  });

  final Source source;
  final Catalog catalog;
  final SourceRegistry? registry;
  final BrowseSelection selection;
  final Stream<void> changes;
  final bool Function() authorized;

  @override
  State<BrowseFilterSheet> createState() => _BrowseFilterSheetState();
}

class _BrowseFilterSheetState extends State<BrowseFilterSheet> {
  late SourceOrder? _order = widget.selection.order;
  late final _draft = Map.of(widget.selection.filters);
  late Future<List<CatalogField>> _offered;
  final _tooLong = <String>{};

  @override
  void initState() {
    super.initState();
    _offered = _choices();
  }

  void _retryChoices() {
    if (!mounted || !widget.authorized()) return;
    setState(() {
      _offered = _choices();
    });
  }

  Future<List<CatalogField>> _choices() async {
    final catalog = widget.catalog;
    if (catalog is! FilteredCatalog || !widget.authorized()) return const [];
    if (catalog is CatalogFilterFields) {
      return catalog.filterFields(widget.source);
    }
    return [
      for (final field in await catalog.filterChoices(widget.source))
        (
          id: field.id,
          label: field.label,
          kind: 'select',
          options: field.options,
          defaultToggle: null,
        ),
    ];
  }

  bool _accepts(CatalogField field, String value) => switch (field.kind) {
    'select' => field.options.contains(value),
    'toggle' => value == 'true' || value == 'false',
    'text' => true,
    _ => false,
  };

  void _editText(String id, String input) {
    final value = input.trim();
    if (value.isEmpty) {
      _draft.remove(id);
    } else {
      _draft[id] = value;
    }
    final tooLong = utf8.encode(value).length > 256;
    if (tooLong != _tooLong.contains(id)) {
      setState(() {
        if (tooLong) {
          _tooLong.add(id);
        } else {
          _tooLong.remove(id);
        }
      });
    }
  }

  void _apply({bool reset = false}) {
    if (!widget.authorized()) return;
    final BrowseSelection result = (
      order: reset ? widget.selection.order : _order,
      filters: reset ? const {} : Map.unmodifiable(_draft),
    );
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.changes,
    builder: (context, _) {
      final s = context.l10n;
      if (!widget.authorized()) {
        return SingleChildScrollView(child: SourceMessage(s.catalogChanged));
      }
      return FutureBuilder<List<CatalogField>>(
        future: _offered,
        builder: (context, snapshot) {
          final fields = snapshot.data ?? const <CatalogField>[];
          final loading = snapshot.connectionState != ConnectionState.done;
          final staged =
              fields.isNotEmpty || widget.selection.filters.isNotEmpty;
          // A guest may change its options between sheet openings. Keep Reset
          // usable without building a menu with a missing selected value.
          final stale =
              !loading &&
              !snapshot.hasError &&
              _draft.entries.any(
                (entry) => !fields.any(
                  (field) =>
                      field.id == entry.key && _accepts(field, entry.value),
                ),
              );
          return ListView(
            shrinkWrap: true,
            padding: Space.sheet,
            children: [
              Text(
                s.catalogFilter,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: Space.md),
              if (staged)
                Wrap(
                  spacing: Space.md,
                  runSpacing: Space.sm,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(s.reset),
                      onPressed: () => _apply(reset: true),
                    ),
                    FilledButton.icon(
                      icon: const Icon(Icons.check_rounded),
                      label: Text(s.apply),
                      onPressed: fields.isEmpty || stale || _tooLong.isNotEmpty
                          ? null
                          : () => _apply(),
                    ),
                  ],
                ),
              for (final order in widget.source.orders)
                ListTile(
                  leading: Icon(
                    _order == order
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                  ),
                  selected: _order == order,
                  title: Text(sourceOrderTitle(order, s)),
                  onTap: () {
                    setState(() => _order = order);
                    if (!staged) _apply();
                  },
                ),
              if (loading)
                const LinearProgressIndicator()
              else if (stale)
                SourceMessage(s.catalogChanged)
              else if (snapshot.hasError)
                SourceRecovery(
                  key: ObjectKey(_offered),
                  issue: SourceFailure.reason(snapshot.error),
                  source: widget.source,
                  registry: widget.registry,
                  retry: _retryChoices,
                )
              else if (fields.isNotEmpty) ...[
                Text(s.catalogFilterHint),
                for (final field in fields)
                  if (field.kind == 'toggle')
                    SwitchListTile(
                      key: ValueKey(field.id),
                      title: MetadataLabel(field.label),
                      value: _draft.containsKey(field.id)
                          ? _draft[field.id] == 'true'
                          : field.defaultToggle ?? false,
                      onChanged: (value) => setState(() {
                        if (value == (field.defaultToggle ?? false)) {
                          _draft.remove(field.id);
                        } else {
                          _draft[field.id] = value.toString();
                        }
                      }),
                    )
                  else if (field.kind == 'text')
                    Padding(
                      key: ValueKey(field.id),
                      padding: const EdgeInsets.only(top: Space.lg),
                      child: TextFormField(
                        initialValue: _draft[field.id],
                        maxLength: 256,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          label: MetadataLabel(field.label),
                          errorText: _tooLong.contains(field.id)
                              ? s.workflowFilterTooLong
                              : null,
                          counterText: '',
                        ),
                        onChanged: (value) => _editText(field.id, value),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(top: Space.lg),
                      child: DropdownButtonFormField<String>(
                        key: ValueKey(field.id),
                        initialValue: _draft[field.id] ?? '',
                        isExpanded: true,
                        decoration: InputDecoration(
                          label: MetadataLabel(field.label),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: '',
                            child: MetadataLabel(s.catalogFilterDefault),
                          ),
                          for (final option in field.options)
                            DropdownMenuItem(
                              value: option,
                              child: MetadataLabel(option),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          if (value.isEmpty) {
                            _draft.remove(field.id);
                          } else {
                            _draft[field.id] = value;
                          }
                        },
                      ),
                    ),
              ],
            ],
          );
        },
      );
    },
  );
}
