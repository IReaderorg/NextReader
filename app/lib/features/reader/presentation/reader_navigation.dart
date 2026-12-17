import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../library/domain/library.dart';
import '../../library/presentation/chapter_actions/chapter_list.dart';
import '../domain/reader_options.dart';

/// Observe brief taps without taking the long-press or pan recognizer away
/// from selectable text. A second pointer, movement or long hold cancels it.
class ReaderTouchSurface extends StatefulWidget {
  const ReaderTouchSurface({
    super.key,
    required this.options,
    required this.onAction,
    required this.child,
  });
  final ReaderOptions options;
  final ValueChanged<ReadingAction> onAction;
  final Widget child;

  @override
  State<ReaderTouchSurface> createState() => _ReaderTouchSurfaceState();
}

class _ReaderTouchSurfaceState extends State<ReaderTouchSurface> {
  PointerDownEvent? _start;
  Timer? _timeout;

  void _clear() {
    _start = null;
    _timeout?.cancel();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      if (_start != null || event.buttons != 1) {
        _clear();
        return;
      }
      _start = event;
      _timeout = Timer(const Duration(milliseconds: 330), _clear);
    },
    onPointerMove: (event) {
      final down = _start;
      if (down != null && (down.position - event.position).distance > 12) {
        _clear();
      }
    },
    onPointerCancel: (_) => _clear(),
    onPointerUp: (event) {
      final down = _start;
      _clear();
      if (down == null || down.pointer != event.pointer) return;
      final width = context.size?.width ?? 0;
      if (width > 0) {
        widget.onAction(widget.options.tap(event.localPosition.dx / width));
      }
    },
    child: widget.child,
  );
}

class ReaderNavigationBar extends StatefulWidget {
  const ReaderNavigationBar({
    super.key,
    required this.index,
    required this.count,
    required this.progress,
    required this.seek,
    required this.previous,
    required this.next,
    required this.chapters,
  });
  final int index, count;
  final ValueListenable<double> progress;
  final ValueChanged<double>? seek;
  final VoidCallback? previous, next;
  final VoidCallback chapters;

  @override
  State<ReaderNavigationBar> createState() => _ReaderNavigationBarState();
}

class _ReaderNavigationBarState extends State<ReaderNavigationBar> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final current = labels.formatNumber(widget.index + 1);
    final total = labels.formatNumber(widget.count);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.seek != null)
                ValueListenableBuilder<double>(
                  valueListenable: widget.progress,
                  builder: (context, value, _) {
                    final progress = _drag ?? value;
                    final percentage =
                        '${labels.formatNumber((progress * 100).round())}%';
                    return Row(
                      children: [
                        Expanded(
                          child: Slider(
                            key: const Key('reader-progress'),
                            value: progress,
                            semanticFormatterCallback: (_) => percentage,
                            onChanged: (n) => setState(() => _drag = n),
                            onChangeEnd: (n) {
                              setState(() => _drag = null);
                              widget.seek?.call(n);
                            },
                          ),
                        ),
                        Text(
                          percentage,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ],
                    );
                  },
                ),
              Row(
                children: [
                  IconButton(
                    onPressed: widget.previous,
                    icon: const Icon(Icons.chevron_left),
                    tooltip: labels.previousChapter,
                  ),
                  Expanded(
                    child: TextButton.icon(
                      key: const Key('reader-chapters'),
                      onPressed: widget.chapters,
                      icon: const Icon(Icons.format_list_bulleted_rounded),
                      label: Text(
                        '${labels.chapters} · $current/$total',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: widget.next,
                    icon: const Icon(Icons.chevron_right),
                    tooltip: labels.nextChapter,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<int?> chooseReaderChapter(
  BuildContext context,
  List<ChapterInfo> chapters,
  List<bool> marks,
  int index,
) => sheet<int>(context, _ChapterPicker(chapters, marks, index));

class _ChapterPicker extends StatefulWidget {
  const _ChapterPicker(this.chapters, this.marks, this.index);
  final List<ChapterInfo> chapters;
  final List<bool> marks;
  final int index;
  @override
  State<_ChapterPicker> createState() => _ChapterPickerState();
}

class _ChapterPickerState extends State<_ChapterPicker> {
  final _scroll = ScrollController();
  String _term = '';
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final visible = [
      for (final (i, row) in widget.chapters.indexed)
        if (_term.isEmpty || row.title.toLowerCase().contains(_term)) i,
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: Space.gutter,
          child: TextField(
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              labelText: strings.searchChapters,
            ),
            onChanged: (value) {
              if (_scroll.hasClients) _scroll.jumpTo(0);
              setState(() => _term = value.trim().toLowerCase());
            },
          ),
        ),
        const SizedBox(height: Space.md),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: visible.isEmpty
                ? Center(child: Text(strings.noMatchesFound))
                : ChapterList(
                    header: const SizedBox.shrink(),
                    count: visible.length,
                    controller: _scroll,
                    anchor: _term.isEmpty ? widget.index : null,
                    row: (context, position) {
                      final i = visible[position];
                      final row = widget.chapters[i];
                      return ListTile(
                        leading: Text(strings.formatNumber(i + 1)),
                        title: Text(
                          row.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: i == widget.index,
                        trailing: widget.marks[i]
                            ? Icon(
                                Icons.bookmark_rounded,
                                semanticLabel: strings.bookmarked,
                              )
                            : row.wasRead
                            ? Icon(
                                Icons.done_rounded,
                                semanticLabel: strings.read,
                              )
                            : null,
                        onTap: () => Navigator.pop(context, i),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
