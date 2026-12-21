import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../domain/shared_translation.dart';

String sharingError(AppStrings s, Object? error) => switch (error) {
  SharingFailure(issue: SharingIssue.unconfigured) => s.sharingMissing,
  SharingFailure(issue: SharingIssue.changed) => s.sharingChanged,
  SharingFailure(issue: SharingIssue.exists) => s.sharingExists,
  SharingFailure(issue: SharingIssue.denied) => s.sharingDenied,
  SharingFailure(issue: SharingIssue.invalid) => s.sharingInvalid,
  SharingFailure(issue: SharingIssue.partial) => s.sharingPartial,
  _ => s.sharingUnavailable,
};

class CommunityTranslationSettings extends StatefulWidget {
  const CommunityTranslationSettings({
    super.key,
    required this.repository,
    required this.reading,
  });

  final SharedTranslations repository;
  final ReadingPreferences reading;

  @override
  State<CommunityTranslationSettings> createState() => _CommunityTranslationSettingsState();
}

class _CommunityTranslationSettingsState extends State<CommunityTranslationSettings> {
  late final _options = widget.reading.sharedTranslation;
  late final _name = TextEditingController(text: _options.contributor);
  late final _language = TextEditingController(text: _options.language);
  late bool _first = _options.askCommunityFirst;
  late bool _offer = _options.offerContribution;
  late bool _aiOnly = _options.aiOnly;
  late double _rating = _options.minimumRating;
  late Future<String> _endpoint = widget.repository.endpoint();
  bool _busy = false;
  bool _online = false;

  @override
  void dispose() {
    _name.dispose();
    _language.dispose();
    super.dispose();
  }

  Future<void> _health(String url) async {
    if (_busy || widget.reading.incognito) return;
    final s = context.l10n;
    if (!await confirmReaderAction(context, s.sharingHealth, s.sharingHealthHint(url)) ||
        !mounted || widget.reading.incognito) return;
    setState(() {
      _busy = true;
      _online = false;
    });
    try {
      await widget.repository.health(url);
      if (mounted) setState(() => _online = true);
    } catch (error) {
      if (mounted) notify(context, sharingError(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.reading.saveSharing(SharingOptions(
        contributor: _name.text.trim(), language: _language.text.trim(),
        askCommunityFirst: _first, minimumRating: _rating,
        offerContribution: _offer, aiOnly: _aiOnly,
      ));
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) notify(context, context.l10n.readingRuleStorage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(s.sharingTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                FutureBuilder(
                  future: _endpoint,
                  builder: (context, result) {
                    if (result.connectionState != ConnectionState.done) {
                      return const LinearProgressIndicator();
                    }
                    final url = result.data;
                    return SettingsGroup(children: [
                      ActionTile(
                        icon: _online ? Icons.cloud_done_outlined : Icons.cloud_outlined,
                        title: _online ? s.sharingConnected : s.sharingBackend,
                        subtitle: url ?? sharingError(s, result.error),
                        onTap: _busy || widget.reading.incognito ? null : url == null
                            ? () => setState(() => _endpoint = widget.repository.endpoint())
                            : () => _health(url),
                      ),
                      if (url != null)
                        TextButton.icon(
                          icon: const Icon(Icons.network_check_rounded),
                          onPressed: _busy || widget.reading.incognito ? null : () => _health(url),
                          label: Text(s.sharingHealth),
                        ),
                    ]);
                  },
                ),
                const SizedBox(height: Space.lg),
                TextField(
                  controller: _name, maxLength: 48, enabled: !_busy,
                  decoration: InputDecoration(labelText: s.sharingName,
                    helperText: s.sharingNameHint, helperMaxLines: 3),
                ),
                TextField(
                  controller: _language, maxLength: 12, enabled: !_busy,
                  decoration: InputDecoration(labelText: s.readingRuleTo,
                    helperText: s.sharingLanguage, helperMaxLines: 3),
                ),
                SettingsGroup(children: [
                  SwitchListTile(
                    title: Text(s.sharingFirst), subtitle: Text(s.sharingFirstHint),
                    value: _first, onChanged: _busy ? null : (value) => setState(() => _first = value),
                  ),
                  SwitchListTile(
                    title: Text(s.sharingOffer), subtitle: Text(s.sharingOfferHint),
                    value: _offer, onChanged: _busy ? null : (value) => setState(() => _offer = value),
                  ),
                  if (_offer)
                    SwitchListTile(
                      title: Text(s.sharingAiOnly),
                      value: _aiOnly, onChanged: _busy ? null : (value) => setState(() => _aiOnly = value),
                    ),
                  ListTile(title: Text(s.sharingRating(_rating.toStringAsFixed(1)))),
                  Slider(
                    value: _rating, max: 5, divisions: 10,
                    label: _rating.toStringAsFixed(1),
                    onChanged: _busy ? null : (value) => setState(() => _rating = value),
                  ),
                ]),
                const SizedBox(height: Space.lg),
                FilledButton(onPressed: _busy ? null : _save, child: Text(s.save)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
