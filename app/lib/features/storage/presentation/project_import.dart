import 'package:material_ui/material_ui.dart';

import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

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
  }) async {
    final s = context.l10n;
    final values = await showInputPrompt(
      context,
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
