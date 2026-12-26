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
import 'reader_translation_controls.dart';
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
    _coverSession = _security.coverSession;
    _security.addListener(_privacyChanged);
    _reading.addListener(_privacyChanged);
    _changes.addListener(close);
  }

  final SubtitleTranslator _service;
  final SecurityController _security;
  final ReadingPreferences _reading;
  late final int _coverSession;
  final Listenable _changes;
  final String target;
  // The engine advances this revision for translation configuration edits.
  final int revision;
  String? _token;
  bool _closed = false;
  VoidCallback? _cancelReview;

  bool get _allowed =>
      !_closed &&
      _security.coverSession == _coverSession &&
      !_security.sealed &&
      !_reading.incognito;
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

enum _Choice { configure, advanced, approve }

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
    // Protect the gap before the session owns its listeners. A privacy or
    // settings change during load invalidates even a successful response.
    final coverSession = security.coverSession;
    var stale = false;
    void invalidate() => stale = true;
    void privacyChanged() {
      if (security.coverSession != coverSession ||
          security.sealed ||
          reading.incognito) {
        invalidate();
      }
    }

    changes.addListener(invalidate);
    security.addListener(privacyChanged);
    reading.addListener(privacyChanged);
    final TranslationSettings settings;
    try {
      settings = await repository.load();
    } catch (_) {
      if (context.mounted && current() && !stale) {
        notify(context, context.l10n.readingRuleLoadFailed);
      }
      return null;
    } finally {
      changes.removeListener(invalidate);
      security.removeListener(privacyChanged);
      reading.removeListener(privacyChanged);
    }
    if (!context.mounted || !current()) return null;
    if (stale) {
      notify(context, context.l10n.translationStale);
      return null;
    }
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
    // Leave the previous approval and its credential behind before editing
    // the shared preferences. Always load a fresh snapshot for the new review.
    final next = await sheet<_Choice>(
      context,
      Builder(
        builder: (context) {
          final s = context.l10n;
          if (security.coverSession != coverSession ||
              SecurityScope.maybeOf(context)?.sealed == true ||
              ReadingScope.maybeOf(context)?.incognito == true) {
            return Padding(
              padding: Space.sheet,
              child: Text(s.subtitleTranslationPrivacy),
            );
          }
          return SingleChildScrollView(
            padding: Space.sheet,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.subtitleReviewSettings,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: Space.md),
                ReaderTranslationControls(
                  repository: repository,
                  changes: changes,
                ),
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, _Choice.advanced),
                  icon: const Icon(Icons.settings_outlined),
                  label: Text(s.translationSettingsTitle),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, _Choice.configure),
                  child: Text(s.done),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!context.mounted ||
        next == null ||
        security.coverSession != coverSession ||
        !current()) {
      return null;
    }
    configured = true;
    if (next == _Choice.advanced) await configure();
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
  DeviceModelState? _modelIssue;
  bool _stale = false;

  bool get _current =>
      mounted &&
      widget.session._allowed &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    _key.addListener(_credentialChanged);
    widget.session._cancelReview = () {
      _stale = true;
      _key.clear();
      if (mounted && ModalRoute.of(context)?.isActive == true) {
        setState(() => _consent = false);
      }
    };
  }

  void _credentialChanged() {
    if (_busy || _stale || !_consent && _issue == null) return;
    setState(() {
      _consent = false;
      _issue = null;
    });
  }

  @override
  void dispose() {
    widget.session._cancelReview = null;
    _key.removeListener(_credentialChanged);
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
      _modelIssue = null;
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
          setState(() {
            _modelIssue = status;
            _consent = false;
          });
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
      if (_current) {
        if (failure.issue == TranslationIssue.stale) {
          session.close();
        } else {
          setState(() {
            _issue = failure.issue;
            _consent = false;
          });
        }
      }
    } catch (_) {
      if (_current) {
        setState(() {
          _issue = TranslationIssue.unavailable;
          _consent = false;
        });
      }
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
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.readingRuleEngine,
                      style: theme.textTheme.labelLarge,
                    ),
                    Text(
                      provider.localizedLabel(s),
                      style: theme.textTheme.titleMedium,
                    ),
                    if (server.model.isNotEmpty)
                      Text(server.model, textDirection: TextDirection.ltr),
                    if (!provider.onDevice)
                      Text(server.origin, textDirection: TextDirection.ltr),
                    const SizedBox(height: Space.sm),
                    Text(
                      s.readingRuleLanguagePair(server.source, server.target),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: Space.sm),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => Navigator.pop(context, _Choice.configure),
                      icon: const Icon(Icons.tune_rounded),
                      label: Text(s.subtitleReviewSettings),
                    ),
                  ],
                ),
              ),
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
            if (available && !provider.onDevice) ...[
              const SizedBox(height: Space.md),
              Text(s.subtitleReviewCost),
            ],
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
            if (_modelIssue case final status?)
              Semantics(
                liveRegion: true,
                child: Text(
                  status.messageForModel(
                    s,
                    nano: provider == TranslationProviderKind.geminiNano,
                  ),
                ),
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
