import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../l10n/app_strings.dart';
import '../../library/presentation/backup_preview.dart';
import '../domain/webdav.dart';

class WebDavControls extends StatefulWidget {
  const WebDavControls({super.key, required this.store, this.onChanged});

  final WebDavStore store;
  final VoidCallback? onChanged;

  @override
  State<WebDavControls> createState() => _WebDavControlsState();
}

class _WebDavControlsState extends State<WebDavControls> {
  bool _busy = false;

  Future<void> _transfer(bool upload) async {
    if (_busy) return;
    setState(() => _busy = true);
    final s = context.l10n;
    final action = upload ? s.davUpload : s.davPreview;
    try {
      final input = await showInputPrompt(
        context,
        title: action,
        hint: s.davHelp,
        fields: [
          PromptField(
            'dav-address',
            upload ? s.davFolder : s.davFile,
            keyboardType: TextInputType.url,
          ),
        ],
        action: s.continueAction,
      );
      if (!mounted || input == null) return;
      final url = await widget.store.destination(
        input.single.trim(),
        upload: upload,
      );
      if (!mounted) return;
      final credentials = await showInputPrompt(
        context,
        title: action,
        hint: [url, upload ? s.davShare : s.davFetch, s.davAuth].join('\n\n'),
        fields: [
          PromptField('dav-user', s.davUser),
          PromptField('dav-password', s.davPassword, secret: true),
        ],
        action: action,
      );
      if (!mounted || credentials == null) return;
      final onChanged = widget.onChanged;
      final transfer = widget.store.transfer(
        url: url,
        username: credentials.first,
        password: credentials.last,
        approved: true,
        upload: upload,
        approveRestore: (report) async {
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
            return false;
          }
          final approved = await showBackupPreview(context, report);
          return mounted && approved;
        },
        restored: () {
          if (mounted) notify(context, context.l10n.backupRestoredSuccessfully);
          onChanged?.call();
        },
      );
      credentials.clear();
      await transfer;
      if (!mounted || !upload) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ctx.l10n.backupSaved),
          scrollable: true,
          content: SelectableText(url, textDirection: TextDirection.ltr),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.l10n.close),
            ),
          ],
        ),
      );
    } on WebDavIssue catch (issue) {
      if (!mounted) return;
      final strings = context.l10n;
      notify(context, switch (issue) {
        WebDavIssue.invalid => strings.davInvalid,
        WebDavIssue.uncertain => strings.davUncertain,
        WebDavIssue.busy => strings.davBusy,
        WebDavIssue.expired => strings.davExpired,
        WebDavIssue.failed => strings.davFailed,
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (kIsWeb) {
      return ListTile(title: Text(s.davTitle), subtitle: Text(s.davNative));
    }
    return ExpansionTile(
      title: Text(s.davTitle),
      subtitle: Text(s.davHelp),
      children: [
        if (_busy) const LinearProgressIndicator(),
        ListTile(
          leading: const Icon(Icons.cloud_upload_outlined),
          title: Text(s.davUpload),
          onTap: _busy ? null : () => _transfer(true),
        ),
        ListTile(
          leading: const Icon(Icons.cloud_download_outlined),
          title: Text(s.davPreview),
          onTap: _busy ? null : () => _transfer(false),
        ),
      ],
    );
  }
}
