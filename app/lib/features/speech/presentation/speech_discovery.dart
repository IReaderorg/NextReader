part of 'server_picker.dart';

class _DiscoveryButtons extends StatelessWidget {
  const _DiscoveryButtons({required this.kind, required this.pick});

  final ServerKind kind;
  final ValueChanged<SpeechCatalog>? pick;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: Space.md),
        Text(s.speechDiscovery, style: Theme.of(context).textTheme.titleSmall),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final option in SpeechCatalog.values)
              if (kind == ServerKind.openai || option == SpeechCatalog.voices)
                OutlinedButton(
                  onPressed: pick == null ? null : () => pick!(option),
                  child: Text(switch (option) {
                    SpeechCatalog.voices => s.speechServerVoices,
                    SpeechCatalog.kokoro => s.speechKokoroVoices,
                    SpeechCatalog.models => s.speechServerModels,
                  }),
                ),
          ],
        ),
        Text(
          s.speechOptionalList,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

Future<bool?> _approveDiscovery(
  BuildContext context,
  SpeechServer server,
  SpeechCatalog catalog,
  bool Function() current,
) async {
  final url = Uri.parse(server.address).replace(path: catalog.path);
  final hasKey = speechKeys.supports(server) && await speechKeys.has(server);
  if (!context.mounted || !current()) {
    return null;
  }
  var useKey = false;
  return showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        return AlertDialog(
          title: Text(s.speechDiscovery),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(url.toString(), textDirection: TextDirection.ltr),
              const SizedBox(height: Space.md),
              Text(s.speechDiscoveryConsent),
              if (hasKey)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: useKey,
                  title: Text(s.speechDiscoveryKey),
                  onChanged: (value) => update(() => useKey = value == true),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, useKey),
              child: Text(s.speechFetchOptions),
            ),
          ],
        );
      },
    ),
  );
}

class _CatalogPicker extends StatefulWidget {
  const _CatalogPicker({
    required this.catalog,
    required this.items,
    required this.selected,
  });
  final SpeechCatalog catalog;
  final List<String> items;
  final String selected;

  @override
  State<_CatalogPicker> createState() => _CatalogPickerState();
}

class _CatalogPickerState extends State<_CatalogPicker> {
  late List<String> _items = widget.items;
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final query = value.trim().toLowerCase();
    setState(() {
      _items = query.isEmpty
          ? widget.items
          : [
              for (final item in widget.items)
                if (item.toLowerCase().contains(query)) item,
            ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 540),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(Space.md),
              child: TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clear,
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _query.clear();
                            _filter('');
                          },
                        ),
                  labelText: widget.catalog == SpeechCatalog.models
                      ? s.speechServerModels
                      : s.speechServerVoices,
                ),
                onChanged: _filter,
                onSubmitted: (_) {
                  if (_items.length == 1) Navigator.pop(context, _items.single);
                },
              ),
            ),
            Expanded(
              child: _items.isEmpty
                  ? Center(child: Text(s.speechNoOptions))
                  : ListView.builder(
                      itemCount: _items.length,
                      itemBuilder: (context, index) {
                        final id = _items[index];
                        return ListTile(
                          title: Text(id, textDirection: TextDirection.ltr),
                          selected: id == widget.selected,
                          trailing: id == widget.selected
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.pop(context, id),
                        );
                      },
                    ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
          ],
        ),
      ),
    );
  }
}
