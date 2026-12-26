import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/presentation/backup_preview.dart';
import '../../security/security_controller.dart';
import '../domain/webdav.dart';

class WebDavControls extends StatefulWidget {
  const WebDavControls({
    super.key,
    required this.store,
    this.onChanged,
    this.backupBusy = false,
    this.runExclusive,
  });

  final WebDavStore store;
  final VoidCallback? onChanged;
  final bool backupBusy;
  final Future<void> Function(Future<void> Function())? runExclusive;

  @override
  State<WebDavControls> createState() => _WebDavControlsState();
}

class _WebDavControlsState extends State<WebDavControls> {
  bool _busy = false;
  String? _destination;
  bool _upload = false;

  String _issue(AppStrings strings, Object issue) => switch (issue) {
    WebDavIssue.invalid => strings.davInvalid,
    WebDavIssue.uncertain => strings.davUncertain,
    WebDavIssue.busy => strings.davBusy,
    WebDavIssue.expired => strings.davExpired,
    _ => strings.davFailed,
  };

  Future<void> _start(bool upload) async {
    if (_busy || widget.backupBusy) return;
    final run = widget.runExclusive;
    if (run == null) {
      await _transfer(upload);
    } else {
      await run(() => _transfer(upload));
    }
  }

  Future<void> _transfer(bool upload) async {
    final s = context.l10n;
    final store = widget.store;
    final page = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    var invalidated = false;
    ModalRoute<dynamic>? preview;
    bool restricted() =>
        security?.sealed == true ||
        security?.coverSession != session ||
        reading?.incognito == true;
    bool current() =>
        mounted &&
        !invalidated &&
        !restricted() &&
        page?.isCurrent == true &&
        widget.store == store &&
        SecurityScope.maybeOf(context) == security &&
        ReadingScope.maybeOf(context) == reading;
    if (!current()) {
      if (reading?.incognito == true) notify(context, s.backupPrivate);
      return;
    }
    void invalidate() {
      if (!invalidated && !restricted()) return;
      invalidated = true;
      final dialog = preview;
      scheduleMicrotask(() {
        if (mounted && _destination != null) {
          setState(() => _destination = null);
        }
        if (dialog != null && dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
      });
    }

    security?.addListener(invalidate);
    reading?.addListener(invalidate);
    setState(() {
      _busy = true;
      _upload = upload;
    });
    final action = upload ? s.davUpload : s.davPreview;
    try {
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
      if (!mounted || input == null || !current()) return;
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
      if (!current()) {
        credentials.clear();
        return;
      }
      setState(() => _destination = url);
      final onChanged = widget.onChanged;
      final transfer = Future<void>.sync(() => store.transfer(
        url: url,
        username: credentials.first,
        password: credentials.last,
        approved: true,
        upload: upload,
        approveRestore: (report) async {
          if (!mounted || !current() || _destination != url) return false;
          final approved = await showBackupPreview(
            context,
            report,
            onRoute: (route) {
              preview = route;
              if (invalidated) invalidate();
            },
          );
          preview = null;
          return approved && current() && _destination == url;
        },
        restored: () {
          if (mounted && current()) {
            notify(context, context.l10n.backupRestoredSuccessfully);
          }
          onChanged?.call();
        },
      ));
      credentials.clear();
      await transfer;
      if (!mounted || !upload || !current()) return;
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
      if (!mounted || !current()) return;
      notify(context, _issue(context.l10n, issue));
    } finally {
      security?.removeListener(invalidate);
      reading?.removeListener(invalidate);
      if (mounted) {
        setState(() {
          _busy = false;
          _destination = null;
        });
      }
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
        if (_destination case final url?) ...[
          const SizedBox(height: Space.md),
          LinearProgressIndicator(
            semanticsLabel: _upload ? s.davUpload : s.davPreview,
          ),
          const SizedBox(height: Space.sm),
          Text(url, textDirection: TextDirection.ltr),
        ],
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_upload_outlined),
          title: Text(s.davUpload),
          onTap: _busy || widget.backupBusy ? null : () => _start(true),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_download_outlined),
          title: Text(s.davPreview),
          onTap: _busy || widget.backupBusy ? null : () => _start(false),
        ),
      ],
    );
  }
}
