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

  String _issue(AppStrings strings, Object issue) => switch (issue) {
    WebDavIssue.invalid => strings.davInvalid,
    WebDavIssue.uncertain => strings.davUncertain,
    WebDavIssue.busy => strings.davBusy,
    WebDavIssue.expired => strings.davExpired,
    _ => strings.davFailed,
  };

  Future<void> _transfer(bool upload) async {
    if (_busy) return;
    setState(() => _busy = true);
    final s = context.l10n;
    final action = upload ? s.davUpload : s.davPreview;
    try {
      final store = widget.store;
      late String url;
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
        submit: (values) async {
          url = await store.destination(values.single.trim(), upload: upload);
        },
        errorText: _issue,
      );
      if (!mounted || input == null || widget.store != store ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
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
      if (credentials == null) return;
      if (!mounted || widget.store != store ||
          ModalRoute.isCurrentOf(context) != true) {
        credentials.clear();
        return;
      }
      final onChanged = widget.onChanged;
      final transfer = store.transfer(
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
          return mounted && widget.store == store && approved &&
              ModalRoute.isCurrentOf(context) == true;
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
      notify(context, _issue(context.l10n, issue));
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
      tilePadding: EdgeInsets.zero,
      title: Text(s.davTitle),
      children: [
        Text(s.davHelp),
        if (_busy) const LinearProgressIndicator(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_upload_outlined),
          title: Text(s.davUpload),
          onTap: _busy ? null : () => _transfer(true),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_download_outlined),
          title: Text(s.davPreview),
          onTap: _busy ? null : () => _transfer(false),
        ),
      ],
    );
  }
}
