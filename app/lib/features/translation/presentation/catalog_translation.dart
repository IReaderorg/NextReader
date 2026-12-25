import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../device_translation.dart';
import '../../security/security_controller.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'translation_messages.dart';

final catalogSession = ValueNotifier<CatalogSession?>(null);

/// Only holds titles currently presented by the client and a revocable handle.
/// The provider key stays in the engine after the approval sheet closes.
final class CatalogSession {
  CatalogSession._(
    this._service,
    this._token,
    this._security,
    this._reading,
    this.origin,
    this.titles,
    this.descriptions,
  ) {
    _timer = Timer(const Duration(minutes: 30), close);
    _security.addListener(_privacyChanged);
    _reading.addListener(_privacyChanged);
  }

  final CatalogTranslator _service;
  final String _token;
  final SecurityController _security;
  final ReadingPreferences _reading;
  final String origin;
  final bool titles;
  final bool descriptions;
  late final Timer _timer;
  final _translated = <String, String>{};
  Future<void> _pending = Future<void>.value();
  bool _closed = false;
  bool get _allowed => !_closed && !_security.sealed && !_reading.incognito;

  String title(String original) =>
      _allowed ? _translated[original] ?? original : original;

  void _privacyChanged() {
    if (!_allowed) close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer.cancel();
    _security.removeListener(_privacyChanged);
    _reading.removeListener(_privacyChanged);
    _translated.clear();
    if (identical(catalogSession.value, this)) catalogSession.value = null;
    unawaited(_service.revokeCatalog(_token).catchError((Object _) {}));
  }

  // Keep one page in flight at a time. Discard queued work when the source,
  // query, permission or screen changes.
  Future<void> _schedule(Future<void> Function() send) {
    final task = _pending.then((_) async {
      if (_allowed) await send();
    });
    _pending = task.catchError((Object _) => close());
    return task;
  }

  Future<void> loadTitles(
    Iterable<String> titlesToLoad,
    bool Function() current,
  ) {
    if (!titles || !_allowed) return Future<void>.value();
    final list = titlesToLoad.where((value) => value.trim().isNotEmpty).toSet();
    return _schedule(() async {
      if (!current()) return;
      final missing = list
          .where((text) => !_translated.containsKey(text))
          .toList();
      for (var start = 0; start < missing.length; start += 16) {
        if (!_allowed || !current()) return;
        final fields = missing.skip(start).take(16).toList();
        final result = await _service.translateCatalog(
          _token,
          fields,
          description: false,
        );
        if (!_allowed || !current()) return;
        if (result.length != fields.length) {
          throw const TranslationFailure(TranslationIssue.badResponse);
        }
        for (var i = 0; i < fields.length; i++) {
          if (_translated.length >= 256) {
            _translated.remove(_translated.keys.first);
          }
          _translated[fields[i]] = result[i];
        }
      }
    });
  }

  Future<String?> loadDescription(String text, bool Function() current) async {
    if (!descriptions || !_allowed || text.trim().isEmpty) return null;
    String? translated;
    await _schedule(() async {
      if (!current()) return;
      final result = await _service.translateCatalog(_token, [
        text,
      ], description: true);
      if (_allowed && current()) translated = result.single;
    });
    return translated;
  }
}

class CatalogTranslationStatus extends StatelessWidget {
  const CatalogTranslationStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ValueListenableBuilder(
      valueListenable: catalogSession,
      builder: (context, session, _) => session == null
          ? const SizedBox.shrink()
          : ListTile(
              dense: true,
              leading: const Icon(Icons.translate_rounded),
              title: Text(
                s.catalogTextActive(session.origin),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: TextButton(
                onPressed: session.close,
                child: Text(s.catalogTextStop),
              ),
            ),
    );
  }
}

class CatalogTranslationTile extends StatelessWidget {
  const CatalogTranslationTile({
    super.key,
    required this.service,
    required this.server,
    required this.revision,
  });

  final CatalogTranslator service;
  final TranslationServer server;
  final int revision;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (security == null || reading == null) return const SizedBox.shrink();
    final blocked = reading.incognito || security.sealed;
    return ValueListenableBuilder(
      valueListenable: catalogSession,
      builder: (context, session, _) {
        if (session != null) return const CatalogTranslationStatus();
        return ActionTile(
          icon: Icons.translate_outlined,
          title: s.catalogTextTitle,
          subtitle: blocked ? s.catalogTextPrivacy : s.catalogTextHint,
          onTap: blocked
              ? null
              : () => sheet<void>(
                  context,
                  _CatalogApproval(
                    service: service,
                    revision: revision,
                    server: server,
                    security: security,
                    reading: reading,
                  ),
                ),
        );
      },
    );
  }
}

class _CatalogApproval extends StatefulWidget {
  const _CatalogApproval({
    required this.service,
    required this.revision,
    required this.server,
    required this.security,
    required this.reading,
  });

  final CatalogTranslator service;
  final int revision;
  final TranslationServer server;
  final SecurityController security;
  final ReadingPreferences reading;

  @override
  State<_CatalogApproval> createState() => _CatalogApprovalState();
}

class _CatalogApprovalState extends State<_CatalogApproval> {
  final _key = TextEditingController();
  bool _titles = false;
  bool _descriptions = false;
  bool _busy = false;
  TranslationIssue? _issue;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _approve() async {
    if (_busy || widget.security.sealed || widget.reading.incognito) return;
    if (widget.server.provider.requiresKey && _key.text.trim().isEmpty) {
      setState(() => _issue = TranslationIssue.credentials);
      return;
    }
    final service = widget.service;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      if (widget.server.provider.onDevice) {
        final nano =
            widget.server.provider == TranslationProviderKind.geminiNano;
        final status = await DeviceTranslation.models(
          widget.server.source,
          widget.server.target,
          nano: nano,
        );
        if (!mounted) return;
        if (widget.security.sealed ||
            widget.reading.incognito ||
            ModalRoute.of(context)?.isCurrent != true) {
          setState(() => _busy = false);
          return;
        }
        if (status != DeviceModelState.ready) {
          setState(() => _busy = false);
          notify(context, status.messageForModel(context.l10n, nano: nano));
          return;
        }
      }
      final token = await service.approveCatalog(
        revision: widget.revision,
        titles: _titles,
        descriptions: _descriptions,
        apiKey: _key.text,
      );
      if (!mounted ||
          widget.security.sealed ||
          widget.reading.incognito ||
          ModalRoute.of(context)?.isCurrent != true) {
        await service.revokeCatalog(token);
        return;
      }
      _key.clear();
      catalogSession.value?.close();
      catalogSession.value = CatalogSession._(
        service,
        token,
        widget.security,
        widget.reading,
        widget.server.origin,
        _titles,
        _descriptions,
      );
      Navigator.pop(context);
    } on TranslationFailure catch (failure) {
      if (mounted) setState(() => _issue = failure.issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s.catalogTextTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: Space.md),
          Text(
            widget.server.provider.onDevice
                ? DeviceTranslation.supported
                      ? s.deviceCatalog
                      : s.deviceUnsupported
                : s.catalogTextConsent(
                    widget.server.origin,
                    widget.server.target,
                  ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.catalogTextNames),
            value: _titles,
            onChanged: _busy
                ? null
                : (value) => setState(() => _titles = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.catalogTextDescriptions),
            value: _descriptions,
            onChanged: _busy
                ? null
                : (value) => setState(() => _descriptions = value),
          ),
          if (widget.server.provider.onDevice)
            Text(
              widget.server.provider == TranslationProviderKind.geminiNano
                  ? s.deviceNanoManage
                  : s.deviceManageHint,
            )
          else if (widget.server.provider.showLocalNetworkWarning(
            widget.server.endpoint,
          ))
            Text(s.tuningOllamaHttp)
          else if (widget.server.provider ==
              TranslationProviderKind.googleTranslate)
            Text(s.providerGoogleHint)
          else if (kIsWeb)
            Text(s.providerNativeKeys)
          else
            TextField(
              controller: _key,
              enabled: !_busy,
              obscureText: true,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: null,
              maxLength: 512,
              decoration: InputDecoration(
                labelText: s.translationApiKey,
                counterText: '',
              ),
            ),
          if (_issue case final issue?) Text(translationIssueMessage(s, issue)),
          const SizedBox(height: Space.md),
          FilledButton(
            onPressed:
                _busy ||
                    !(_titles || _descriptions) ||
                    (kIsWeb && widget.server.provider.requiresKey) ||
                    (widget.server.provider.onDevice &&
                        !DeviceTranslation.supported)
                ? null
                : _approve,
            child: Text(s.catalogTextEnable),
          ),
        ],
      ),
    );
  }
}
