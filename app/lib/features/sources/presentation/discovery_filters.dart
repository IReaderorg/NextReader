part of 'source_discovery.dart';

enum _Facet {
  include,
  exclude,
  ignore;

  String label(AppStrings s) => switch (this) {
    include => s.sourceDiscoverInclude,
    exclude => s.sourceDiscoverExclude,
    ignore => s.sourceDiscoverIgnore,
  };

  IconData get icon => switch (this) {
    include => Icons.add_circle_outline_rounded,
    exclude => Icons.remove_circle_outline_rounded,
    ignore => Icons.horizontal_rule_rounded,
  };
}

class _DiscoveryFilters extends StatefulWidget {
  const _DiscoveryFilters(this.schema, this.selected);
  final DiscoverySchema schema;
  final DiscoverySelection selected;

  @override
  State<_DiscoveryFilters> createState() => _DiscoveryFiltersState();
}

class _DiscoveryFiltersState extends State<_DiscoveryFilters> {
  late String? _sort = widget.selected.sort;
  late String? _variant = widget.selected.variant;
  late String? _edition = widget.selected.preferredEdition;
  late final _facets = {
    for (final id in widget.selected.include) id: _Facet.include,
    for (final id in widget.selected.exclude) id: _Facet.exclude,
  };

  void _apply() {
    final DiscoverySelection selected = (
      include: [
        for (final entry in _facets.entries)
          if (entry.value == _Facet.include) entry.key,
      ],
      exclude: [
        for (final entry in _facets.entries)
          if (entry.value == _Facet.exclude) entry.key,
      ],
      sort: _sort,
      variant: _variant,
      preferredEdition: _edition,
    );
    Navigator.pop(context, selected);
  }

  Widget _choice(
    String title,
    String empty,
    List<DiscoveryOption> options,
    String? selected,
    ValueChanged<String?> choose,
  ) {
    final index = options.indexWhere((item) => item.key == selected);
    return PopupMenuButton<int>(
      tooltip: title,
      initialValue: index,
      onSelected: (value) =>
          setState(() => choose(value < 0 ? null : options[value].key)),
      itemBuilder: (_) => [
        CheckedPopupMenuItem(value: -1, checked: index < 0, child: Text(empty)),
        for (final (i, option) in options.indexed)
          CheckedPopupMenuItem(
            value: i,
            checked: i == index,
            child: Text(option.label),
          ),
      ],
      child: ListTile(
        title: Text(title),
        subtitle: Text(index < 0 ? empty : options[index].label),
        trailing: const Icon(Icons.arrow_drop_down_rounded),
      ),
    );
  }

  Widget _facet(DiscoveryOption option, AppStrings s) {
    final state = _facets[option.key] ?? _Facet.ignore;
    final full = _facets.length >= 32 && state == _Facet.ignore;
    return PopupMenuButton<_Facet>(
      tooltip: option.label,
      initialValue: state,
      onSelected: (next) => setState(() {
        if (next == _Facet.ignore) {
          _facets.remove(option.key);
        } else {
          _facets[option.key] = next;
        }
      }),
      itemBuilder: (_) => [
        for (final value in _Facet.values)
          CheckedPopupMenuItem(
            value: value,
            checked: state == value,
            enabled: !full || value == _Facet.ignore,
            child: Text(value.label(s)),
          ),
      ],
      child: ListTile(
        leading: Icon(state.icon),
        title: Text(option.label),
        subtitle: Text(state.label(s)),
        trailing: const Icon(Icons.arrow_drop_down_rounded),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final schema = widget.schema;
    final s = context.l10n;
    return ListView.builder(
      padding: Space.sheet,
      itemCount: schema.facets.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.filterAndSort,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: Space.md),
              if (schema.sorts.isNotEmpty ||
                  schema.variants.isNotEmpty ||
                  schema.editions.isNotEmpty)
                SettingsGroup(
                  children: [
                    if (schema.sorts.isNotEmpty)
                      _choice(
                        s.sortBy,
                        s.sortBySourceOrder,
                        schema.sorts,
                        _sort,
                        (value) => _sort = value,
                      ),
                    if (schema.variants.isNotEmpty)
                      _choice(
                        s.sourceDiscoverVariant,
                        s.sourceDiscoverIgnore,
                        schema.variants,
                        _variant,
                        (value) => _variant = value,
                      ),
                    if (schema.editions.isNotEmpty)
                      _choice(
                        s.sourceDiscoverEdition,
                        s.sourceDiscoverIgnore,
                        schema.editions,
                        _edition,
                        (value) => _edition = value,
                      ),
                  ],
                ),
              if (schema.facets.isNotEmpty) ...[
                SectionHeader(s.filters, count: _facets.length),
                Text(s.sourceDiscoverFacets),
              ],
            ],
          );
        }
        if (index <= schema.facets.length) {
          return _facet(schema.facets[index - 1], s);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: Space.lg),
            FilledButton(onPressed: _apply, child: Text(s.apply)),
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, defaultDiscoverySelection),
              child: Text(s.reset),
            ),
          ],
        );
      },
    );
  }
}
