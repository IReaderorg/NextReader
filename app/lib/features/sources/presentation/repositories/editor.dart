import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';

import '../../../../l10n/app_strings.dart';
import '../../domain/repositories/directory.dart';
import '../../domain/source.dart';
import '../shared.dart';

Future<bool?> editRepository(
  BuildContext context,
  RepositoryDirectory directory, {
  RepositoryPin? previous,
}) => sheet<bool>(context, _Editor(directory: directory, previous: previous));

class _Editor extends StatefulWidget {
  const _Editor({required this.directory, this.previous});
  final RepositoryDirectory directory;
  final RepositoryPin? previous;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _name = TextEditingController(text: widget.previous?.name);
  late final _url = TextEditingController(
    text: widget.previous?.url.toString(),
  );
  SourceIssue? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.directory.save(
        _name.text,
        _url.text,
        previous: widget.previous,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = SourceFailure.reason(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.previous == null ? 'Add repository' : 'Edit repository',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: Space.lg),
          TextField(
            controller: _name,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: _url,
            enabled: !_saving,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: 'HTTPS index.json URL',
              hintText: 'https://example.org/sources/index.json',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: Space.md),
          Text(
            'Save a public HTTPS index URL without passwords or access tokens. Refresh it when you want to check for updates.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              _error!.label(context.l10n),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          const SizedBox(height: Space.lg),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: const Text('Save repository'),
          ),
        ],
      ),
    );
  }
}
