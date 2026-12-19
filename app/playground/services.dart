import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/community/domain/community_models.dart';
import 'package:nextreader/features/community/presentation/community_controls.dart';
import 'package:nextreader/features/sources/presentation/installed_source_tile.dart';
import 'package:nextreader/features/speech/presentation/playback_bar.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/editors.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'catalog.dart';

class SourcesExample extends StatefulWidget {
  const SourcesExample({super.key, required this.sample});
  final Preview sample;

  @override
  State<SourcesExample> createState() => _SourcesExampleState();
}

class _SourcesExampleState extends State<SourcesExample> {
  bool enabled = true;
  bool pinned = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final name = widget.sample.longText
        ? s.playgroundLongTitle
        : s.playgroundSampleSource;
    void details() => sheet<void>(
      context,
      SingleChildScrollView(
        padding: Space.sheet,
        child: ListTile(
          title: Text(name),
          subtitle: Text(s.playgroundSynthetic),
          trailing: const CloseButton(),
        ),
      ),
    );
    Widget tile(bool discover) => InstalledSourceTile(
      name: name,
      language: s.locale.languageCode,
      version: 3,
      adult: false,
      enabled: enabled,
      discover: discover,
      isPinned: pinned,
      togglePin: () => setState(() => pinned = !pinned),
      setEnabled: (value) => setState(() => enabled = value),
      onTap: details,
      onLongPress: details,
    );

    return ListView(
      padding: const EdgeInsets.all(Space.lg),
      children: [
        Text(s.sources, style: Theme.of(context).textTheme.titleLarge),
        tile(false),
        if (enabled) ...[const Divider(), tile(true)],
        const SizedBox(height: Space.lg),
        Text(s.playgroundSynthetic),
      ],
    );
  }
}

class SpeechExample extends StatefulWidget {
  const SpeechExample({super.key, required this.sample});
  final Preview sample;

  @override
  State<SpeechExample> createState() => _SpeechExampleState();
}

class _SpeechExampleState extends State<SpeechExample> {
  bool playing = false;
  int chapter = 1, paragraph = 1;
  double rate = 1;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(Space.lg),
            children: [
              Text(s.playgroundSpeechHint, style: type.labelLarge),
              const SizedBox(height: Space.lg),
              Text(
                chapter.isOdd
                    ? widget.sample.title(s)
                    : s.playgroundSampleChapter,
                style: type.headlineSmall,
              ),
              const SizedBox(height: Space.md),
              for (int i = 0; i < 3; i++)
                ListTile(
                  selected: i == paragraph,
                  title: Text(s.playgroundSampleProse),
                  onTap: () => setState(() => paragraph = i),
                ),
            ],
          ),
        ),
        PlaybackBar(
          label: playing ? s.pause : s.play,
          playing: playing,
          toggle: () => setState(() => playing = !playing),
          previousChapter: chapter > 0 ? () => setState(() => chapter--) : null,
          nextChapter: chapter < 2 ? () => setState(() => chapter++) : null,
          previousParagraph: paragraph > 0
              ? () => setState(() => paragraph--)
              : null,
          nextParagraph: paragraph < 2
              ? () => setState(() => paragraph++)
              : null,
          settings: () => sheet<void>(
            context,
            StatefulBuilder(
              builder: (context, update) => SingleChildScrollView(
                padding: Space.sheet,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(s.readingSpeed, style: type.titleMedium),
                    Semantics(
                      label: s.readingSpeed,
                      child: Slider(
                        value: rate,
                        min: 0.5,
                        max: 2,
                        divisions: 15,
                        label: rate.toStringAsFixed(1),
                        onChanged: (value) => update(() => rate = value),
                      ),
                    ),
                    Text(s.playgroundSpeechHint),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class CommunityExample extends StatefulWidget {
  const CommunityExample({super.key});

  @override
  State<CommunityExample> createState() => _CommunityExampleState();
}

class _CommunityExampleState extends State<CommunityExample> {
  bool connected = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (!connected) {
      return CommunityErrorPanel(
        title: s.community,
        issue: CommunityIssue.unavailable,
        retry: () => setState(() => connected = true),
      );
    }
    return EmptyPanel(
      title: s.community,
      message: s.playgroundSynthetic,
      action: OutlinedButton(
        onPressed: () => setState(() => connected = false),
        child: Text(s.reset),
      ),
    );
  }
}

class TranslationExample extends StatefulWidget {
  const TranslationExample({super.key});

  @override
  State<TranslationExample> createState() => _TranslationExampleState();
}

class _TranslationExampleState extends State<TranslationExample> {
  final repository = _Glossary();

  Future<void> edit() async {
    await sheet<bool>(
      context,
      RuleEditor(
        repository: repository,
        kind: RuleKind.glossary,
        bookId: null,
        revision: 0,
        entry: repository.entry,
        onConflict: repository.reset,
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final entry = repository.entry;
    return ListView(
      padding: const EdgeInsets.all(Space.lg),
      children: [
        Text(s.translation, style: Theme.of(context).textTheme.titleLarge),
        if (entry != null)
          ListTile(title: Text(entry.source), subtitle: Text(entry.target)),
        const SizedBox(height: Space.md),
        FilledButton(
          key: const Key('sample-edit-rule'),
          onPressed: edit,
          child: Text(
            entry == null ? s.readingRuleAddTerm : s.readingRuleEditTerm,
          ),
        ),
        const SizedBox(height: Space.md),
        Text(s.playgroundSynthetic),
      ],
    );
  }
}

/// Just the value under edit. No translation provider or processing in this target.
class _Glossary implements TranslationRepository {
  TextRule? entry;

  @override
  Future<TranslationSettings> load() async =>
      TranslationSettings(ReadingRules([?entry]), null);

  @override
  Future<void> putRule(TextRule entry, {required int revision}) async {
    this.entry = entry;
  }

  @override
  Future<void> removeRule(String id, {required int revision}) => reset();

  @override
  Future<void> reset() async {
    entry = null;
  }

  @override
  Future<void> moveRule(
    String id,
    int direction, {
    required int revision,
  }) async => throw UnsupportedError('moveRule');

  @override
  Future<String> prepareText(
    int bookId,
    String text, {
    required bool glossary,
  }) async => throw UnsupportedError('prepareText');

  @override
  Future<void> setServer(TranslationServer? server) async =>
      throw UnsupportedError('setServer');
}
