import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// A dialog belongs to the connection that opened it. Removing the editor
/// must never pop a different route that happened to be on top.
mixin ProjectPromptOwner<T extends StatefulWidget> on State<T> {
  ModalRoute<dynamic>? _projectPrompt;

  void rememberProjectPrompt(ModalRoute<dynamic> route) {
    if (identical(_projectPrompt, route)) return;
    _projectPrompt = route;
    if (!mounted) {
      dismissProjectPrompt();
      return;
    }
    unawaited(
      route.popped.then<void>((_) {
        if (identical(_projectPrompt, route)) _projectPrompt = null;
      }),
    );
  }

  void dismissProjectPrompt() {
    final route = _projectPrompt;
    _projectPrompt = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    dismissProjectPrompt();
    super.dispose();
  }
}

/// The editors keep their own session, revision and confirmation checks.
enum ProjectImport {
  personal,
  community;

  String _destination(AppStrings s) =>
      this == personal ? s.personalDatabase : s.communityServerTitle;

  Widget button(BuildContext context, {required VoidCallback? onPressed}) {
    final s = context.l10n;
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.file_download_outlined),
      label: Semantics(
        label: _destination(s),
        child: Text(this == personal ? s.importAction : s.cloudImportConfig),
      ),
    );
  }

  Future<String?> prompt(
    BuildContext context, {
    bool replacesProjects = false,
    ValueChanged<ModalRoute<dynamic>>? onRoute,
  }) async {
    final s = context.l10n;
    final values = await showInputPrompt(
      context,
      onRoute: onRoute,
      title: _destination(s),
      hint: switch (this) {
        ProjectImport.personal => s.cloudImportConfig,
        ProjectImport.community when replacesProjects =>
          s.syncConfigImportReplace,
        ProjectImport.community => s.cloudImportHint,
      },
      action: this == personal ? s.continueAction : s.importAction,
      fields: [
        PromptField(
          this == personal ? 'personal-import' : 'supabase-import-input',
          s.cloudConfigInput,
          lines: this == personal ? 5 : 6,
        ),
      ],
    );
    return values?.single;
  }
}

/// Stack in reading order when the localized controls cannot share a row.
class ProjectActions extends StatelessWidget {
  const ProjectActions(this.children, {super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.start,
    overflowAlignment: OverflowBarAlignment.start,
    spacing: Space.sm,
    overflowSpacing: Space.sm,
    children: children,
  );
}
