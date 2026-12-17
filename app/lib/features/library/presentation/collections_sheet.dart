import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';

class CollectionsSheet extends StatefulWidget {
  const CollectionsSheet({super.key, required this.library, this.bookId});
  final LibraryRepository library;
  final int? bookId;
  @override
  State<CollectionsSheet> createState() => _CollectionsSheetState();
}

class _CollectionsSheetState extends State<CollectionsSheet> {
  final name = TextEditingController();
  bool busy = false;
  late Future<List<Collection>> rows;
  final checked = <int>{};

  Future<List<Collection>> _load() async {
    final items = await widget.library.collections();
    if (widget.bookId != null) {
      checked.clear();
      checked.addAll(await widget.library.bookCollections(widget.bookId!));
    }
    return items;
  }

  @override
  void initState() {
    super.initState();
    rows = _load();
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<bool> _update(Future<void> Function() action) async {
    if (busy) return false;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) {
        setState(() {
          rows = _load();
        });
      }
      return true;
    } catch (_) {
      if (mounted) {
        notify(
          context,
          'Could not change this category. Check the name and try again.',
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _create() async {
    final text = name.text.trim();
    if (text.isEmpty) return;
    await _update(() async {
      await widget.library.createCollection(text, bookId: widget.bookId);
      if (mounted) name.clear();
    });
  }

  Future<void> _remove(Collection c) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete “${c.name}”?'),
        content: const Text('The books will stay in your library.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      final deleted = await _update(
        () => widget.library.deleteCollection(c.id),
      );
      if (mounted && deleted) Navigator.pop(context, Collection.all);
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.bookId;
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      children: [
        Text(
          id == null ? 'Categories' : 'Organize book',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: name,
          maxLength: 80,
          onSubmitted: (_) => _create(),
          decoration: InputDecoration(
            hintText: 'New category',
            counterText: '',
            suffixIcon: IconButton(
              tooltip: 'Create category',
              icon: const Icon(Icons.add_rounded),
              onPressed: busy ? null : _create,
            ),
          ),
        ),
        const SizedBox(height: Space.md),
        if (id == null)
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: const Text('All books'),
            onTap: () => Navigator.pop(context, Collection.all),
          ),
        FutureBuilder<List<Collection>>(
          future: rows,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return TextButton(
                onPressed: () => setState(() {
                  rows = _load();
                }),
                child: const Text('Try again'),
              );
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            return Column(
              children: [
                for (final c in snapshot.data!)
                  if (id == null)
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(c.name),
                      onTap: () => Navigator.pop(context, c),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: 'Delete category',
                        onPressed: () => _remove(c),
                      ),
                    )
                  else
                    CheckboxListTile(
                      title: Text(c.name),
                      value: checked.contains(c.id),
                      onChanged: busy
                          ? null
                          : (value) => _update(
                              () => widget.library.assign(
                                c.id,
                                id,
                                value ?? false,
                              ),
                            ),
                    ),
              ],
            );
          },
        ),
        const SizedBox(height: Space.md),
        FilledButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
