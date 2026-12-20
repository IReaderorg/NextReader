part of 'app_strings.dart';

Future<void> showLanguagePicker(
  BuildContext context, {
  required String selected,
  required FutureOr<void> Function(String tag) onSelected,
}) async {
  final current = AppStrings.localeFor(selected)?.toLanguageTag() ?? '';
  final next = await sheet<String>(context, _LanguagePicker(selected: current));
  if (next == null || next == current || !context.mounted) return;
  await onSelected(next);
}

class _LanguagePicker extends StatefulWidget {
  const _LanguagePicker({required this.selected});
  final String selected;

  @override
  State<_LanguagePicker> createState() => _LanguagePickerState();
}

class _LanguagePickerState extends State<_LanguagePicker> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final languages = ['', ...AppStrings._names.keys]
        .where(
          (tag) =>
              query.isEmpty ||
              tag.toLowerCase().contains(query) ||
              strings.languageName(tag).toLowerCase().contains(query),
        )
        .toList();
    return ListView.builder(
      shrinkWrap: true,
      padding: Space.sheet,
      itemCount: 1 + (languages.isEmpty ? 1 : languages.length),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                strings.appLanguage,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: Space.md),
              TextField(
                decoration: InputDecoration(
                  labelText: strings.search,
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
              ),
              const SizedBox(height: Space.sm),
            ],
          );
        }
        if (languages.isEmpty) {
          return ListTile(title: Text(strings.noResultsFound));
        }
        final tag = languages[index - 1];
        final active = tag == widget.selected;
        final locale = AppStrings.localeFor(tag);
        return ListTile(
          title: Text(
            strings.languageName(tag),
            locale: locale,
            style: locale == null
                ? null
                : TextStyle(
                    fontFamilyFallback: ReaderDesign.uiFallback(locale),
                  ),
          ),
          selected: active,
          leading: tag.isEmpty ? const Icon(Icons.language_rounded) : null,
          trailing: active ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.pop(context, tag),
        );
      },
    );
  }
}
