import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'catalog.dart';
import 'preview.dart';
import 'preview_options.dart';

class Playground extends StatefulWidget {
  const Playground({super.key, required this.initial});
  final Preview initial;

  @override
  State<Playground> createState() => _PlaygroundState();
}

class _PlaygroundState extends State<Playground> {
  late final sample = ValueNotifier(widget.initial);
  int reset = 0;

  @override
  void dispose() {
    sample.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: sample,
    builder: (context, current, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      initialRoute: Navigator.defaultRouteName,
      onGenerateTitle: (context) => context.l10n.playgroundTitle,
      locale: AppStrings.localeFor(current.locale),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      localeListResolutionCallback: AppStrings.resolve,
      theme: previewTheme(current),
      themeAnimationDuration: current.appearance == Appearance.ink
          ? Duration.zero
          : kThemeAnimationDuration,
      home: Builder(
        builder: (context) {
          final s = context.l10n;
          final wide = MediaQuery.sizeOf(context).width >= Space.rail;
          final catalog = _Catalog(
            sample: current,
            onSelect: (next) {
              if (!wide) Navigator.pop(context);
              sample.value = next;
            },
          );
          return Scaffold(
            drawer: wide ? null : Drawer(child: SafeArea(child: catalog)),
            appBar: AppBar(
              leading: wide
                  ? null
                  : Builder(
                      builder: (context) => IconButton(
                        key: const Key('playground-catalog'),
                        tooltip: s.playgroundCatalog,
                        icon: const Icon(Icons.menu),
                        onPressed: Scaffold.of(context).openDrawer,
                      ),
                    ),
              title: Text(
                current.story.label(s),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                IconButton(
                  key: const Key('playground-controls'),
                  tooltip: s.playgroundOptions,
                  icon: const Icon(Icons.tune),
                  onPressed: () => sheet<void>(context, PreviewOptions(sample)),
                ),
                IconButton(
                  tooltip: s.reset,
                  icon: const Icon(Icons.restart_alt),
                  onPressed: () {
                    reset++;
                    sample.value = Preview(story: current.story);
                  },
                ),
              ],
            ),
            body: SafeArea(
              child: Row(
                children: [
                  if (wide) ...[
                    SizedBox(width: 280, child: catalog),
                    const VerticalDivider(width: 1),
                  ],
                  Expanded(
                    child: ColoredBox(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: SizedBox.fromSize(
                            size: current.size,
                            child: StoryView(
                              key: ValueKey((current.uri, reset)),
                              sample: current,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _Catalog extends StatefulWidget {
  const _Catalog({required this.sample, required this.onSelect});
  final Preview sample;
  final ValueChanged<Preview> onSelect;

  @override
  State<_Catalog> createState() => _CatalogState();
}

class _CatalogState extends State<_Catalog> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Space.md),
          child: Text(s.playgroundTitle, style: type.titleMedium),
        ),
        Padding(
          padding: const EdgeInsets.all(Space.md),
          child: TextField(
            key: const Key('catalog-filter'),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              labelText: s.playgroundCatalog,
            ),
            onChanged: (value) =>
                setState(() => query = value.trim().toLowerCase()),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey(query),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final section in Section.values)
                  ..._items(section, s, type),
                Padding(
                  padding: const EdgeInsets.all(Space.lg),
                  child: Text(s.playgroundSynthetic, style: type.bodySmall),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Iterable<Widget> _items(Section section, AppStrings s, TextTheme type) sync* {
    final current = widget.sample;
    final entries = <({String id, String label, Preview target})>[
      if (section == Section.states)
        for (final scene in Scene.values)
          (
            id: 'state-${scene.name}',
            label: scene.label(s),
            target: current.copyWith(story: Story.states, scene: scene),
          )
      else
        for (final story in Story.values.where(
          (story) => story.section == section,
        ))
          (
            id: story.id,
            label: story.label(s),
            target: current.copyWith(story: story),
          ),
    ];
    bool showHeading = true;
    for (final entry in entries) {
      if (![
        entry.id,
        entry.label,
        section.label(s),
      ].any((label) => label.toLowerCase().contains(query))) {
        continue;
      }
      if (showHeading) {
        showHeading = false;
        yield Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.md,
            Space.lg,
            Space.xs,
          ),
          child: Text(section.label(s), style: type.titleSmall),
        );
      }
      yield ListTile(
        key: Key('choose-${entry.id}'),
        selected:
            current.story == entry.target.story &&
            current.scene == entry.target.scene,
        title: Text(entry.label),
        onTap: () => widget.onSelect(entry.target),
      );
    }
  }
}
