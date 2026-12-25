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
    switch (order) {
      SourceOrder.latest => strings.latest,
      SourceOrder.popular => strings.popularBook,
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
  late Future<List<SourceFilterChoice>> _offered;

  @override
  void initState() {
    super.initState();
    _offered = _choices();
  }

  Future<List<SourceFilterChoice>> _choices() async {
    final catalog = widget.catalog;
    if (catalog is! FilteredCatalog || !widget.authorized()) return const [];
    return catalog.filterChoices(widget.source);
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
      return FutureBuilder<List<SourceFilterChoice>>(
        future: _offered,
        builder: (context, snapshot) {
          final fields = snapshot.data ?? const <SourceFilterChoice>[];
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
                      field.id == entry.key &&
                      field.options.contains(entry.value),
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
                      onPressed: fields.isEmpty || stale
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
                  issue: SourceFailure.reason(snapshot.error),
                  source: widget.source,
                  registry: widget.registry,
                  retry: () => setState(() {
                    _offered = _choices();
                  }),
                )
              else if (fields.isNotEmpty) ...[
                Text(s.catalogFilterHint),
                for (final field in fields)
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
