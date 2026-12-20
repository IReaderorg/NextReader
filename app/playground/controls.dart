import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import 'books.dart';
import 'catalog.dart';

class ControlExample extends StatefulWidget {
  const ControlExample({
    super.key,
    required this.sample,
    required this.settings,
  });
  final Preview sample;
  final ReadingPreferences settings;

  @override
  State<ControlExample> createState() => _ControlExampleState();
}

class _ControlExampleState extends State<ControlExample> {
  bool active = false;
  double value = 0.4;
  String query = '';

  void toggle() => setState(() => active = !active);

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final type = theme.textTheme;
    final title = widget.sample.title(s);
    final story = widget.sample.story;

    Widget swatch(Color color, {BorderRadius corners = Space.control}) =>
        Container(
          width: Space.section * 2,
          height: Space.section * 2,
          decoration: BoxDecoration(
            color: color,
            border: Border.all(color: colors.outline),
            borderRadius: corners,
          ),
        );

    final choices = switch (story) {
      Story.colors => <Widget>[
        for (final color in [
          colors.primary,
          colors.onPrimary,
          colors.primaryContainer,
          colors.secondary,
          colors.tertiary,
          colors.surface,
          colors.onSurface,
          colors.outline,
          colors.error,
        ])
          swatch(color),
      ],
      Story.typography => [
        for (final style in [
          type.headlineLarge,
          type.headlineMedium,
          type.headlineSmall,
          type.titleLarge,
          type.titleMedium,
          type.bodyLarge,
          type.bodyMedium,
          type.labelLarge,
          type.labelSmall,
        ])
          SizedBox(
            width: double.infinity,
            child: Text(title, style: style),
          ),
      ],
      Story.spacing => [
        for (final gap in [
          Space.xs,
          Space.sm,
          Space.md,
          Space.lg,
          Space.page,
          Space.xl,
          Space.section,
          Space.target,
        ])
          Row(
            children: [
              SizedBox(
                width: Space.target,
                child: Text(s.formatNumber(gap.round())),
              ),
              ColoredBox(
                color: colors.primary,
                child: SizedBox(width: gap, height: Space.lg),
              ),
            ],
          ),
      ],
      Story.shapes => [
        for (final radius in [
          Space.book,
          Space.control,
          Space.card,
          Space.pill,
        ])
          swatch(colors.primaryContainer, corners: radius),
      ],
      Story.motion => [
        AnimatedAlign(
          alignment: active
              ? AlignmentDirectional.centerEnd
              : AlignmentDirectional.centerStart,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kThemeAnimationDuration,
          child: swatch(colors.primary),
        ),
        FilledButton(onPressed: toggle, child: Text(s.playgroundMotion)),
      ],
      Story.elevation => [
        for (final level in [0, 1, 3, 6, 8, 12])
          Material(
            elevation: level.toDouble(),
            borderRadius: Space.control,
            child: SizedBox.square(
              dimension: Space.section * 2,
              child: Center(child: Text(s.formatNumber(level))),
            ),
          ),
      ],
      Story.buttons => [
        FilledButton(onPressed: toggle, child: Text(s.save)),
        FilledButton.tonal(onPressed: toggle, child: Text(s.open)),
        OutlinedButton(onPressed: toggle, child: Text(s.retry)),
        TextButton(onPressed: toggle, child: Text(s.cancel)),
        if (active)
          Icon(
            Icons.check_circle,
            key: const Key('sample-activated'),
            semanticLabel: s.playgroundSuccess,
          ),
      ],
      Story.icons => [
        for (final tab in ReaderTab.values)
          IconButton(
            tooltip: tab.title(s),
            icon: Icon(tab.icon),
            isSelected: query == tab.name,
            selectedIcon: const Icon(Icons.check_circle),
            onPressed: () => setState(() => query = tab.name),
          ),
      ],
      Story.fields => [
        TextField(
          decoration: InputDecoration(labelText: s.search, hintText: title),
          onChanged: (text) => setState(() => query = text),
        ),
        Text(query),
      ],
      Story.search => [
        SearchBar(
          hintText: s.search,
          leading: const Icon(Icons.search),
          onChanged: (text) => setState(() => query = text),
        ),
        if (title.toLowerCase().contains(query.toLowerCase())) Text(title),
      ],
      Story.switches => [
        SwitchListTile(
          title: Text(title),
          value: active,
          onChanged: (_) => toggle(),
        ),
      ],
      Story.checkboxes => [
        CheckboxListTile(
          title: Text(title),
          value: active,
          onChanged: (_) => toggle(),
        ),
      ],
      Story.sliders => [
        Semantics(
          label: s.readingSpeed,
          child: Slider(
            value: value,
            onChanged: (v) => setState(() => value = v),
          ),
        ),
        Text(s.formatNumber((value * 100).round())),
      ],
      Story.dialog || Story.sheet => [
        FilledButton(
          key: const Key('sample-open'),
          onPressed: () async {
            if (story == Story.sheet) {
              await showAppearance(context, widget.settings);
            } else {
              final confirmed = await confirmReaderAction(
                context,
                s.downloadClearTitle,
                s.downloadClearHint,
                action: s.downloadClearAll,
              );
              if (mounted) setState(() => active = confirmed);
            }
          },
          child: Text(
            story == Story.sheet ? s.appearance : s.downloadClearQueue,
          ),
        ),
        if (active) Text(s.downloadCleared),
      ],
      _ => throw StateError(story.id),
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Space.page),
      child: Wrap(
        spacing: Space.md,
        runSpacing: Space.lg,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: choices,
      ),
    );
  }
}

class NavigationExample extends StatefulWidget {
  const NavigationExample({super.key});
  @override
  State<NavigationExample> createState() => _NavigationExampleState();
}

class _NavigationExampleState extends State<NavigationExample> {
  ReaderTab tab = ReaderTab.library;
  bool shortcut = false;

  void _select(ReaderTab next, {bool showShortcut = false}) {
    setState(() {
      tab = next;
      shortcut = showShortcut;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rail = MediaQuery.sizeOf(context).width >= Space.rail;
    final navigation = ReaderNavigation(
      selected: tab,
      rail: rail,
      onSelect: _select,
      onShortcut: (next) => _select(next, showShortcut: true),
    );
    final title = shortcut
        ? tab.shortcutTitle(context.l10n)
        : tab.title(context.l10n);
    final body = Expanded(child: Center(child: Text(title)));
    return rail
        ? Row(children: [navigation, body])
        : Column(children: [body, navigation]);
  }
}

class StateExample extends StatefulWidget {
  const StateExample({super.key, required this.sample});
  final Preview sample;
  @override
  State<StateExample> createState() => _StateExampleState();
}

class _StateExampleState extends State<StateExample> {
  late Scene scene = widget.sample.story == Story.emptyPanel
      ? Scene.empty
      : widget.sample.scene;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final (title, message, icon) = switch (scene) {
      Scene.empty => (
        s.downloadEmpty,
        s.downloadEmptyHint,
        Icons.download_outlined,
      ),
      Scene.error => (
        s.downloadLoadFailed,
        s.downloadStorageIssue,
        Icons.error_outline,
      ),
      Scene.offline => (
        s.playgroundOffline,
        s.downloadUnavailable,
        Icons.cloud_off,
      ),
      Scene.partial => (
        s.playgroundPartial,
        s.downloadSkippedBooks(1),
        Icons.warning_amber,
      ),
      Scene.success => (
        s.playgroundSuccess,
        s.downloadQueuedChapters(3),
        Icons.check_circle_outline,
      ),
      Scene.loading => (s.loading, s.loading, Icons.hourglass_empty),
    };
    return KeyedSubtree(
      key: Key('state-${scene.name}'),
      child: scene == Scene.loading
          ? Center(
              child: MediaQuery.disableAnimationsOf(context)
                  ? Icon(Icons.hourglass_empty, semanticLabel: s.loading)
                  : CircularProgressIndicator(semanticsLabel: s.loading),
            )
          : EmptyPanel(
              title: title,
              message: message,
              icon: icon,
              action: switch (scene) {
                Scene.error || Scene.offline || Scene.partial => FilledButton(
                  onPressed: () => setState(() => scene = Scene.success),
                  child: Text(s.retry),
                ),
                _ => null,
              },
            ),
    );
  }
}
