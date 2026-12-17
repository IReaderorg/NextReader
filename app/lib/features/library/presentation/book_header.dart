import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';

Future<void> _copy(BuildContext context, String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) notify(context, 'Copied');
  } catch (_) {
    if (context.mounted) notify(context, 'Could not copy this text.');
  }
}

/// IReader's ModernBookHeader and BookStatsCard for both local and online books.
class BookHeader extends StatelessWidget {
  const BookHeader({
    super.key,
    required this.title,
    required this.author,
    this.source,
    this.tracked = false,
    this.onTrack,
    required this.chapters,
    required this.read,
    required this.cover,
  });
  final String title;
  final String author;
  final String? source;
  final bool tracked;
  final VoidCallback? onTrack;
  final int chapters;
  final int read;
  final Widget Function(double width) cover;

  void _preview(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) {
      final size = MediaQuery.sizeOf(context);
      final width = (size.height * .50).clamp(96.0, size.width * .78);
      return Dialog(
        backgroundColor: Colors.transparent,
        child: GestureDetector(
          onTap: () => Navigator.pop(context),
          child: InteractiveViewer(child: Center(child: cover(width))),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final colors = theme.colorScheme;
    final large = MediaQuery.textScalerOf(context).scale(16) >= 20.8;
    final width = large ? 88.0 : 104.0;
    final progress = chapters == 0 ? 0.0 : (read / chapters).clamp(0.0, 1.0);
    Widget stat(
      String value,
      String label, {
      int flex = 10,
      VoidCallback? onTap,
    }) => Expanded(
      flex: flex,
      child: InkWell(
        borderRadius: Space.control,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(value, textAlign: TextAlign.center, style: type.titleSmall),
              const SizedBox(height: 2),
              Text(
                label,
                textAlign: TextAlign.center,
                style: type.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(26),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Semantics(
                    label: 'Book cover',
                    button: true,
                    child: InkWell(
                      onTap: () => _preview(context),
                      borderRadius: Space.control,
                      child: ClipRRect(
                        borderRadius: Space.control,
                        child: SizedBox(
                          width: width,
                          height: width * 1.5,
                          child: FittedBox(
                            fit: BoxFit.cover,
                            child: cover(width),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (source?.isNotEmpty == true) ...[
                          Text(
                            source!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type.labelMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Semantics(
                          header: true,
                          child: GestureDetector(
                            onLongPress: () => _copy(context, title),
                            onTap: () => showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                content: SelectableText(title),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Close'),
                                  ),
                                  TextButton(
                                    onPressed: () => _copy(context, title),
                                    child: const Text('Copy title'),
                                  ),
                                ],
                              ),
                            ),
                            child: Text(
                              title,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  (large ? type.titleMedium : type.titleLarge)
                                      ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                        if (author.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            author,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.primaryContainer.withValues(
                              alpha: .68,
                            ),
                            borderRadius: Space.pill,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            child: Wrap(
                              spacing: 5,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Icon(
                                  Icons.info_rounded,
                                  color: colors.onPrimaryContainer,
                                  size: 14,
                                ),
                                Text(
                                  'Unknown',
                                  style: type.labelMedium?.copyWith(
                                    color: colors.onPrimaryContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.md),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    stat('$chapters', 'Chapters'),
                    stat('$read', 'Read'),
                    stat(
                      tracked ? 'Tracked' : 'Not tracked',
                      'Tracking',
                      flex: 16,
                      onTap: onTrack,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Space.sm),
              LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                borderRadius: Space.pill,
                backgroundColor: colors.primary.withValues(alpha: .12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BookSynopsis extends StatefulWidget {
  const BookSynopsis({super.key, required this.text});
  final String text;
  @override
  State<BookSynopsis> createState() => _BookSynopsisState();
}

class _BookSynopsisState extends State<BookSynopsis> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.text.trim().isEmpty) return const SizedBox.shrink();
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 120),
      alignment: Alignment.topCenter,
      child: InkWell(
        onTap: () => setState(() => expanded = !expanded),
        onLongPress: () => _copy(context, widget.text),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Synopsis',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      color: theme.colorScheme.primary,
                      semanticLabel: expanded
                          ? 'Collapse synopsis'
                          : 'Expand synopsis',
                    ),
                  ],
                ),
              ),
              Text(
                widget.text.trim(),
                maxLines: expanded ? null : 4,
                overflow: expanded ? null : TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  height: 22 / 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
