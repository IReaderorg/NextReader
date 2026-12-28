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
      final name = _name.text.trim();
      await widget.directory.save(
        name.isEmpty && widget.previous == null
            ? RepositoryPin.indexUrl(_url.text.trim()).host
            : name,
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
    final s = context.l10n;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.previous == null ? s.repositoryAdd : s.repositoryEdit,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: Space.lg),
          TextField(
            controller: _name,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: s.name,
              hintText: widget.previous == null ? s.optional : null,
              border: const OutlineInputBorder(),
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
            decoration: InputDecoration(
              labelText: s.sourceInstallUrl,
              hintText: s.sourceInstallExample,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: Space.md),
          Text(
            s.repositoryPublicHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              _error!.label(s),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          const SizedBox(height: Space.lg),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(s.repositorySave),
          ),
        ],
      ),
    );
  }
}
