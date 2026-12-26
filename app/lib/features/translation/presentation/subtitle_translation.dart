import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../security/security_controller.dart';
import '../device_translation.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'editors.dart' show TranslationEngineLabel;
import 'translation_credentials.dart';
import 'translation_messages.dart';

/// Owned by one subtitle track. Only the engine holds the provider credential.
final class SubtitleTranslationSession {
  SubtitleTranslationSession._(
    this._service,
    this._security,
    this._reading,
    this._changes,
    this.target,
    this.revision,
  ) {
    _security.addListener(_privacyChanged);
    _reading.addListener(_privacyChanged);
    _changes.addListener(close);
  }

  final SubtitleTranslator _service;
  final SecurityController _security;
  final ReadingPreferences _reading;
  final Listenable _changes;
  final String target;
  // The engine advances this revision for translation configuration edits.
  final int revision;
  String? _token;
  bool _closed = false;
  VoidCallback? _cancelReview;

  bool get _allowed => !_closed && !_security.sealed && !_reading.incognito;
  bool get active => _allowed && _token != null;

  void _privacyChanged() {
    if (!_allowed) close();
  }

  Future<List<String>> translate(List<String> lines) async {
    if (!active) throw const TranslationFailure(TranslationIssue.cancelled);
    if (lines.isEmpty) return const [];
    final request = List<String>.unmodifiable(lines);
    final result = await _service.translateSubtitles(_token!, request);
    if (!active) throw const TranslationFailure(TranslationIssue.cancelled);
    if (result.length != request.length) {
      throw const TranslationFailure(TranslationIssue.badResponse);
    }
    return result;
  }

  void _revoke(String token) {
    unawaited(_service.revokeSubtitles(token).catchError((Object _) {}));
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _security.removeListener(_privacyChanged);
    _reading.removeListener(_privacyChanged);
    _changes.removeListener(close);
    final token = _token;
    _token = null;
    if (token != null) _revoke(token);
    _cancelReview?.call();
    _cancelReview = null;
  }
}

enum _Choice { configure, approve }

Future<SubtitleTranslationSession?> reviewSubtitleTranslation(
  BuildContext context, {
  required TranslationService service,
  required TranslationRepository repository,
  required Listenable changes,
  required Future<void> Function() configure,
}) async {
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  if (security == null ||
      reading == null ||
      security.sealed ||
      reading.incognito) {
    notify(context, context.l10n.subtitleTranslationPrivacy);
    return null;
  }
  if (service is! SubtitleTranslator) {
    notify(context, context.l10n.savedTranslationUnavailable);
    return null;
  }

  bool current() =>
      context.mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
      identical(reading, ReadingScope.maybeOf(context)) &&
      !security.sealed &&
      !reading.incognito;

  var configured = false;
  while (context.mounted && current()) {
    final TranslationSettings settings;
    try {
      settings = await repository.load();
    } catch (_) {
      if (context.mounted && current()) {
        notify(context, context.l10n.readingRuleLoadFailed);
      }
      return null;
    }
    if (!context.mounted || !current()) return null;
    final server = settings.server;
    if (server == null) {
      if (configured) return null;
    } else {
      final session = SubtitleTranslationSession._(
        service as SubtitleTranslator,
        security,
        reading,
        changes,
        server.target,
        settings.rules.revision,
      );
      var accepted = false;
      try {
        final choice = await sheet<_Choice>(
          context,
          _SubtitleReview(
            session: session,
            server: server,
            revision: settings.rules.revision,
          ),
        );
        if (!context.mounted || !current() || !session._allowed) return null;
        if (choice == _Choice.approve && session.active) {
          accepted = true;
          return session;
        }
        if (choice != _Choice.configure) return null;
      } finally {
        if (!accepted) session.close();
      }
    }
    configured = true;
    await configure();
  }
  return null;
}

class _SubtitleReview extends StatefulWidget {
  const _SubtitleReview({
    required this.session,
    required this.server,
    required this.revision,
  });

  final SubtitleTranslationSession session;
  final TranslationServer server;
  final int revision;

  @override
  State<_SubtitleReview> createState() => _SubtitleReviewState();
}

class _SubtitleReviewState extends State<_SubtitleReview> {
  final _key = TextEditingController();
  bool _consent = false;
  bool _busy = false;
  TranslationIssue? _issue;

  bool get _current =>
      mounted &&
      widget.session._allowed &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    widget.session._cancelReview = () {
      _key.clear();
      if (mounted && ModalRoute.of(context)?.isActive == true) {
        setState(() => _consent = false);
      }
    };
  }

  @override
  void dispose() {
    widget.session._cancelReview = null;
    _key.dispose();
    super.dispose();
  }

  Future<void> _approve() async {
    if (_busy || !_consent || !_current) return;
    final server = widget.server;
    final session = widget.session;
    if (server.provider.requiresKey && _key.text.trim().isEmpty) {
      setState(() => _issue = TranslationIssue.credentials);
      return;
    }
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      if (server.provider.onDevice) {
        final nano = server.provider == TranslationProviderKind.geminiNano;
        final status = await DeviceTranslation.models(
          server.source,
          server.target,
          nano: nano,
        );
        if (!mounted || !_current) return;
        if (status != DeviceModelState.ready) {
          notify(context, status.messageForModel(context.l10n, nano: nano));
          return;
        }
        await DeviceTranslation.bindWorker();
        if (!_current) return;
      }
      final token = await session._service.approveSubtitles(
        revision: widget.revision,
        apiKey: _key.text,
        consent: _consent,
      );
      // Dismissing the sheet, locking or editing settings can race approval.
      if (!mounted || !_current) {
        session._revoke(token);
        return;
      }
      _key.clear();
      session._token = token;
      Navigator.pop(context, _Choice.approve);
    } on TranslationFailure catch (failure) {
      if (_current) setState(() => _issue = failure.issue);
    } catch (_) {
      if (_current) setState(() => _issue = TranslationIssue.unavailable);
    } finally {
      if (mounted && session._allowed && !session.active) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final server = widget.server;
    final provider = server.provider;
    final available =
        !(kIsWeb && provider.requiresKey) &&
        (!provider.onDevice || DeviceTranslation.supported);
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.subtitleTranslationTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: Space.md),
          if (!widget.session._allowed)
            Text(
              widget.session._security.sealed ||
                      widget.session._reading.incognito
                  ? s.subtitleTranslationPrivacy
                  : s.translationStale,
            )
          else ...[
            ActionTile(
              icon: Icons.translate_rounded,
              title: provider.localizedLabel(s),
              subtitle: [
                if (server.model.isNotEmpty) server.model,
                s.readingRuleLanguagePair(server.source, server.target),
              ].join(' · '),
              onTap: _busy
                  ? null
                  : () => Navigator.pop(context, _Choice.configure),
            ),
            if (!provider.onDevice)
              Text(
                server.origin,
                textDirection: TextDirection.ltr,
                style: theme.textTheme.bodyMedium,
              ),
            const SizedBox(height: Space.md),
            if (provider.onDevice && !DeviceTranslation.supported)
              Text(s.deviceUnsupported)
            else
              TranslationCredentials(
                server: server,
                controller: _key,
                enabled: !_busy,
                helperText: s.readingRuleApiKeyHint,
              ),
            if (available)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                  provider.onDevice
                      ? s.subtitleTranslationDevice
                      : s.subtitleTranslationConsent,
                ),
                value: _consent,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _consent = value == true),
              ),
            if (_issue case final issue?)
              Semantics(
                liveRegion: true,
                child: Text(
                  translationIssueMessage(s, issue),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: Space.md),
            if (available)
              FilledButton(
                onPressed: !_busy && _consent ? _approve : null,
                child: Text(s.translate),
              ),
          ],
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
        ],
      ),
    );
  }
}
