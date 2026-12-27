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
  bool _applying = false;
  int _review = 0;
  WebDavIssue? _failure;
  bool _checked = false;
  bool _uncertain = false;
  VoidCallback? _expire;
  Object? _owner;
  Object? _reading;
  int? _session;
  bool _restricted = false;

  void _invalidate({bool replaced = false}) {
    _review++;
    _expire?.call();
    _destination = null;
    _failure = null;
    // A lock discards the address and approval, but does not establish
    // whether an interrupted upload reached the server.
    if (replaced) _uncertain = false;
    _checked = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final restricted = security?.sealed == true || reading?.incognito == true;
    final replaced =
        !identical(_owner, security) || !identical(_reading, reading);
    if (replaced ||
        _session != security?.coverSession ||
        _restricted != restricted) {
      _invalidate(replaced: replaced);
    }
    _owner = security;
    _reading = reading;
    _session = security?.coverSession;
    _restricted = restricted;
  }

  @override
  void didUpdateWidget(WebDavControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.store, oldWidget.store)) _invalidate(replaced: true);
  }

  @override
  void dispose() {
    _expire?.call();
    super.dispose();
  }

  String _issue(AppStrings strings, Object issue) => switch (issue) {
    WebDavIssue.invalid => strings.davInvalid,
    WebDavIssue.uncertain => strings.davUncertain,
    WebDavIssue.busy => strings.davBusy,
    WebDavIssue.expired => strings.davExpired,
    _ => strings.davFailed,
  };

  Future<void> _start(bool upload) async {
    if (_busy ||
        widget.backupBusy ||
        _restricted ||
        ModalRoute.isCurrentOf(context) != true ||
        (upload && _uncertain && !_checked)) {
      return;
    }
    final store = widget.store;
    final run = widget.runExclusive;
    if (run == null) {
      await _transfer(upload);
    } else {
      await run(() async {
        if (mounted &&
            !_busy &&
            !_restricted &&
            identical(widget.store, store)) {
          await _transfer(upload);
        }
      });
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
    ModalRoute<dynamic>? activeDialog;
    bool restricted() =>
        security?.sealed == true ||
        security?.coverSession != session ||
        reading?.incognito == true;
    bool valid() =>
        mounted &&
        !invalidated &&
        !restricted() &&
        page?.isActive == true &&
        identical(widget.store, store) &&
        identical(SecurityScope.maybeOf(context), security) &&
        identical(ReadingScope.maybeOf(context), reading);
    bool current() => valid() && page?.isCurrent == true;
    if (!current()) {
      if (reading?.incognito == true) notify(context, s.backupPrivate);
      return;
    }
    void invalidate() {
      invalidated = true;
      final dialog = activeDialog;
      scheduleMicrotask(() {
        if (mounted && identical(_expire, invalidate) && _destination != null) {
          setState(() => _destination = null);
        }
        if (dialog != null && dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
      });
    }

    void observe() {
      if (restricted()) invalidate();
    }

    void track(ModalRoute<dynamic> route) {
      // A closing prompt may rebuild while the next review is appearing.
      if (!invalidated && !route.isCurrent) return;
      activeDialog = route;
      if (invalidated) invalidate();
    }

    _expire = invalidate;
    security?.addListener(observe);
    reading?.addListener(observe);
    setState(() {
      _busy = true;
    });
    final action = upload ? s.davUpload : s.davPreview;
    try {
      late String url;
      final input = await showInputPrompt(
        context,
        onRoute: track,
        title: action,
        hint: [s.davTitle, s.davHelp].join('\n\n'),
        fields: [
          PromptField(
            'dav-address',
            upload ? s.davFolder : s.davFile,
            keyboardType: TextInputType.url,
          ),
        ],
        action: s.continueAction,
        submit: (values) async {
          if (!valid()) throw WebDavIssue.expired;
          url = await store.destination(values.single.trim(), upload: upload);
          if (!valid()) throw WebDavIssue.expired;
        },
        errorText: _issue,
      );
      activeDialog = null;
      if (input == null) return;
      input.clear();
      if (!mounted || !current()) return;
      final credentials = await showDialog<List<String>>(
        context: context,
        builder: (ctx) {
          track(ModalRoute.of(ctx)!);
          if (!valid()) return const SizedBox.shrink();
          return _DavApproval(url: url, upload: upload);
        },
      );
      activeDialog = null;
      if (credentials == null) return;
      if (!current()) {
        credentials.clear();
        return;
      }
      setState(() {
        _upload = upload;
        _applying = false;
        _destination = url;
        _failure = null;
        if (upload) {
          _uncertain = false;
          _checked = false;
        }
      });
      final onChanged = widget.onChanged;
      final transfer = Future<void>.sync(
        () => store.transfer(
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
              onRoute: track,
            );
            activeDialog = null;
            if (!approved || !current() || _destination != url) return false;
            setState(() => _applying = true);
            return true;
          },
          restored: () {
            if (mounted && current()) {
              notify(context, context.l10n.backupRestoredSuccessfully);
            }
            onChanged?.call();
          },
        ),
      );
      credentials.clear();
      await transfer;
      if (!mounted || !upload || !current()) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          track(ModalRoute.of(ctx)!);
          if (!valid()) return const SizedBox.shrink();
          return AlertDialog(
            title: Text(ctx.l10n.backupSaved),
            scrollable: true,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(ctx.l10n.davFile),
                SelectableText(url, textDirection: TextDirection.ltr),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(ctx.l10n.close),
              ),
            ],
          );
        },
      );
    } on WebDavIssue catch (issue) {
      if (!mounted ||
          !identical(store, widget.store) ||
          !identical(security, _owner) ||
          !identical(reading, _reading)) {
        return;
      }
      if (!(upload && issue == WebDavIssue.uncertain) && !current()) return;
      setState(() {
        if (issue == WebDavIssue.uncertain) {
          _review++;
          _uncertain = true;
          _checked = false;
        } else {
          _failure = issue;
        }
      });
    } finally {
      _expire = null;
      security?.removeListener(observe);
      reading?.removeListener(observe);
      if (mounted) {
        setState(() {
          _busy = false;
          _applying = false;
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
    if (_restricted) {
      return ListTile(
        title: Text(s.davTitle),
        subtitle: ReadingScope.maybeOf(context)?.incognito == true
            ? Text(s.backupPrivate)
            : null,
        enabled: false,
      );
    }
    final busy = _busy || widget.backupBusy;
    final canUpload = !busy && (!_uncertain || _checked);
    final review = _review;
    final progress = _upload
        ? s.davUpload
        : _applying
        ? s.restore
        : s.davPreview;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(s.davTitle),
      children: [
        Text(s.davHelp),
        if (_uncertain) ...[
          const SizedBox(height: Space.md),
          Semantics(liveRegion: true, child: Text(s.davUncertain)),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(s.libraryCareDavChecked),
            value: _checked,
            onChanged: busy
                ? null
                : (v) {
                    if (!mounted ||
                        review != _review ||
                        !_uncertain ||
                        _restricted ||
                        _busy ||
                        widget.backupBusy) {
                      return;
                    }
                    setState(() => _checked = v == true);
                  },
          ),
        ],
        if (_failure case final failure?) ...[
          const SizedBox(height: Space.md),
          Semantics(liveRegion: true, child: Text(_issue(s, failure))),
        ],
        if (_destination case final url?) ...[
          const SizedBox(height: Space.md),
          Text(progress),
          LinearProgressIndicator(semanticsLabel: progress),
          const SizedBox(height: Space.sm),
          Text(url, textDirection: TextDirection.ltr),
        ],
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_upload_outlined),
          title: Text(s.davUpload),
          subtitle: Text(
            (_upload && _failure != null) || _uncertain
                ? s.libraryCareDavRestart
                : s.davFolder,
          ),
          onTap: canUpload ? () => _start(true) : null,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_download_outlined),
          title: Text(s.davPreview),
          subtitle: Text(
            !_upload && _failure != null ? s.libraryCareDavRestart : s.davFile,
          ),
          onTap: busy ? null : () => _start(false),
        ),
      ],
    );
  }
}

/// This route can be dismissed independently of the underlying settings
/// page when its session expires. Credentials never become page state.
class _DavApproval extends StatefulWidget {
  const _DavApproval({required this.url, required this.upload});

  final String url;
  final bool upload;

  @override
  State<_DavApproval> createState() => _DavApprovalState();
}

class _DavApprovalState extends State<_DavApproval> {
  final _user = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final action = widget.upload ? s.davUpload : s.davPreview;
    return AlertDialog(
      scrollable: true,
      title: Text(s.davTitle),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.davFile, style: Theme.of(context).textTheme.labelLarge),
          Text(widget.url, textDirection: TextDirection.ltr),
          const SizedBox(height: Space.md),
          Text(widget.upload ? s.davShare : s.davFetch),
          const SizedBox(height: Space.sm),
          Text(s.davAuth),
          for (final secret in [false, true])
            Padding(
              padding: const EdgeInsets.only(top: Space.md),
              child: TextFormField(
                key: ValueKey(secret ? 'dav-password' : 'dav-user'),
                controller: secret ? _password : _user,
                obscureText: secret,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                textDirection: secret ? TextDirection.ltr : null,
                textInputAction: secret
                    ? TextInputAction.done
                    : TextInputAction.next,
                decoration: InputDecoration(
                  labelText: secret ? s.davPassword : s.davUser,
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
          },
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () {
            if (ModalRoute.isCurrentOf(context) != true) return;
            final values = [_user.text, _password.text];
            _user.clear();
            _password.clear();
            Navigator.pop(context, values);
          },
          child: Text(action),
        ),
      ],
    );
  }
}
