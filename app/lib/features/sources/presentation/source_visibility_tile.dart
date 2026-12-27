import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/registry.dart';
import 'shared.dart';

class SourceVisibilityTile extends StatefulWidget {
  const SourceVisibilityTile({super.key, required this.registry});
  final SourceRegistry registry;

  @override
  State<SourceVisibilityTile> createState() => _SourceVisibilityTileState();
}

class _SourceVisibilityTileState extends State<SourceVisibilityTile> {
  late Future<void> _load = widget.registry.load();

  @override
  void didUpdateWidget(SourceVisibilityTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.registry, widget.registry)) {
      _load = widget.registry.load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    key: ObjectKey(widget.registry),
    future: _load,
    builder: (context, snapshot) {
      final s = context.l10n;
      if (snapshot.hasError &&
          snapshot.connectionState == ConnectionState.done) {
        return ListTile(
          title: Text(s.showNsfwContent),
          subtitle: Text(sourceMessage(s, snapshot.error)),
          trailing: IconButton(
            tooltip: s.retry,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => setState(() {
              _load = widget.registry.reload();
            }),
          ),
        );
      }
      return StreamBuilder<void>(
        stream: widget.registry.changes,
        builder: (context, _) => SwitchListTile.adaptive(
          title: Text(s.showNsfwContent),
          subtitle: Text(s.displayAdultContentInSearchResults),
          value: widget.registry.showAdult,
          onChanged: snapshot.connectionState != ConnectionState.done
              ? null
              : (show) async {
                  final registry = widget.registry;
                  try {
                    await registry.setShowAdult(show);
                  } catch (error) {
                    if (context.mounted &&
                        identical(widget.registry, registry)) {
                      notify(context, sourceMessage(context.l10n, error));
                    }
                  }
                },
        ),
      );
    },
  );
}
