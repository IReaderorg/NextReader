import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../domain/source.dart';

class ExtensionInventory extends StatefulWidget {
  const ExtensionInventory({
    super.key,
    required this.entries,
    this.review,
    this.repository,
  });
  final ValueChanged<ExtensionListing>? review;
  final Uri? repository;
  final List<ExtensionListing> entries;
  @override
  State<ExtensionInventory> createState() => _ExtensionInventoryState();
}

class _ExtensionInventoryState extends State<ExtensionInventory> {
  String _query = '';

  bool _supported(ExtensionListing listing) {
    if (widget.review == null) return false;
    try {
      listing.scriptUrl(widget.repository);
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scripts = widget.entries.any(_supported);
    final count = widget.entries.length;
    final results = _query.isEmpty
        ? widget.entries
        : widget.entries
              .where(
                (item) => [
                  item.name,
                  item.packageName,
                  item.language,
                  item.id,
                  _format(item.format),
                ].any((field) => field.toLowerCase().contains(_query)),
              )
              .toList();
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        Space.page,
        0,
        Space.page,
        Space.section,
      ),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverList.list(
            children: [
              Text(
                '$count ${count == 1 ? 'extension' : 'extensions'}${scripts ? '' : ' · Preview only'}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: Space.sm),
              Text(
                scripts
                    ? 'Expand a JavaScript extension to review its publisher and website access. Other formats are listed for reference.'
                    : 'No compatible reading rules for these editions. No extension files are fetched.',
              ),
              if (count > 1) ...[
                const SizedBox(height: Space.md),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    labelText: 'Find an extension',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                ),
              ],
              const SizedBox(height: Space.sm),
              if (results.isEmpty)
                const Text('No extensions match your search.'),
            ],
          ),
          SliverList.builder(
            itemCount: results.length,
            itemBuilder: (context, i) => _ExtensionRow(
              results[i],
              _supported(results[i]) ? widget.review : null,
            ),
          ),
        ],
      ),
    );
  }
}

String _format(ExtensionFormat format) => switch (format) {
  ExtensionFormat.ireader => 'IReader APK / JAR',
  ExtensionFormat.ireaderJs => 'IReader Kotlin/JS',
  ExtensionFormat.lnreader => 'LNReader JavaScript',
};

class _ExtensionRow extends StatelessWidget {
  const _ExtensionRow(this.item, this.review);
  final ValueChanged<ExtensionListing>? review;
  final ExtensionListing item;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: ValueKey((item.format, item.packageName)),
    tilePadding: EdgeInsets.zero,
    title: Text(item.name),
    subtitle: Text(
      [
        _format(item.format),
        item.language,
        'v${item.version}',
        if (item.adult) '18+',
      ].join(' · '),
    ),
    expandedAlignment: AlignmentDirectional.centerStart,
    childrenPadding: const EdgeInsets.only(bottom: Space.md),
    children: [
      SelectableText(
        [
          item.packageName,
          'Source ID ${item.id}',
          for (final file in item.files)
            file.hasAuthority ? file.host : Uri.decodeComponent(file.path),
        ].join('\n'),
        style: Theme.of(context).textTheme.bodySmall,
        textDirection: TextDirection.ltr,
      ),
      if (review != null)
        TextButton.icon(
          icon: const Icon(Icons.extension_outlined),
          label: const Text('Review extension'),
          onPressed: () => review!(item),
        ),
    ],
  );
}
