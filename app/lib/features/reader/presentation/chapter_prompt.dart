import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/art_generation.dart';
import '../../community/presentation/generate_artwork.dart';

enum _Focus { auto, character, scene }

typedef _PromptChoice = ({String prompt, bool generate});

/// No provider requests or clipboard writes while choosing or editing a prompt.
Future<void> showChapterPrompt(
  BuildContext context, {
  String book = '',
  required String chapter,
  required String text,
}) async {
  final focus = await showDialog<_Focus>(
    context: context,
    builder: (context) {
      final s = context.l10n;
      return AlertDialog(
        title: Text(s.artModelsChapter),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.readerPromptPrivacy),
            const SizedBox(height: Space.md),
            if (book.isNotEmpty) Text(s.artModelsBook(book)),
            Text(s.artModelsChapterName(chapter)),
            const SizedBox(height: Space.lg),
            Text(
              s.artModelsFocus,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: Space.sm),
            Wrap(
              alignment: WrapAlignment.spaceEvenly,
              children: [
                for (final mode in _Focus.values)
                  TextButton(
                    onPressed: () => Navigator.pop(context, mode),
                    child: Text(switch (mode) {
                      _Focus.auto => s.auto,
                      _Focus.character => s.readingRuleCharacter,
                      _Focus.scene => s.readerScene,
                    }),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
        ],
      );
    },
  );
  if (focus == null || !context.mounted) return;
  final s = context.l10n;
  final excerpt = _excerpt(text, 800);
  final title = _excerpt(chapter, 140);
  final draft = switch (focus) {
    _Focus.auto => s.readerPromptAuto(title, excerpt),
    _Focus.character => s.readerPromptCharacter(title, excerpt),
    _Focus.scene => s.readerPromptScene(title, excerpt),
  };
  final approved = await showDialog<_PromptChoice>(
    context: context,
    builder: (_) => _PromptEditor(initial: draft),
  );
  if (!context.mounted || approved == null || approved.prompt.isEmpty) return;
  if (!approved.generate) {
    await copyText(context, approved.prompt);
    return;
  }
  final result = await generateArtwork(context, initialPrompt: approved.prompt);
  if (!context.mounted || result == null) return;
  final save = await confirmReaderAction(
    context,
    context.l10n.artPreview,
    context.l10n.artSaveHint,
    action: context.l10n.save,
  );
  if (!context.mounted || !save) return;
  try {
    final saved = await saveGeneratedArtwork(result.bytes);
    if (context.mounted && saved) notify(context, context.l10n.artSaved);
  } on ArtGenerationFailure {
    if (context.mounted) notify(context, context.l10n.artSaveFailed);
  }
}

String _excerpt(String value, int limit) {
  if (value.length <= limit) return value.trim();
  if ((value.codeUnitAt(limit) & 0xfc00) == 0xdc00) limit--;
  return value.substring(0, limit).trim();
}

class _PromptEditor extends StatefulWidget {
  const _PromptEditor({required this.initial});
  final String initial;

  @override
  State<_PromptEditor> createState() => _PromptEditorState();
}

class _PromptEditorState extends State<_PromptEditor> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(s.readerArtPrompt),
      content: TextField(
        controller: _text,
        minLines: 5,
        maxLines: 10,
        maxLength: 3000,
        enableSuggestions: false,
        autocorrect: false,
        decoration: InputDecoration(labelText: s.readerPromptLabel),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _text,
          builder: (context, value, _) => TextButton(
            onPressed: value.text.trim().isEmpty
                ? null
                : () => Navigator.pop<_PromptChoice>(context, (
                    prompt: value.text.trim(),
                    generate: true,
                  )),
            child: Text(s.artGenerate),
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _text,
          builder: (context, value, _) => FilledButton(
            onPressed: value.text.trim().isEmpty
                ? null
                : () => Navigator.pop<_PromptChoice>(context, (
                    prompt: value.text.trim(),
                    generate: false,
                  )),
            child: Text(s.copy),
          ),
        ),
      ],
    );
  }
}
