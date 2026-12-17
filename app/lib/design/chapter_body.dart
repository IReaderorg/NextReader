import 'package:material_ui/material_ui.dart';

import '../settings.dart';

class ReadingScope extends InheritedNotifier<ReadingPreferences> {
  const ReadingScope({
    super.key,
    required ReadingPreferences preferences,
    required super.child,
  }) : super(notifier: preferences);

  static ReadingPreferences? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadingScope>()?.notifier;
}

class ChapterBody extends StatelessWidget {
  const ChapterBody({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: SelectableText(
        text,
        style:
            ReadingScope.maybeOf(context)?.prose ??
            Theme.of(context).textTheme.bodyLarge,
      ),
    ),
  );
}
