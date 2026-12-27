import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart' show Space;
import 'package:nextreader/l10n/app_strings.dart';

/// Owned by one gallery or story. Closing that view also retires its dialog,
/// even if another route (such as the app lock) now covers it.
class ImagePageJump {
  DialogRoute<int>? _route;

  bool get active => _route != null;

  Future<int?> show(
    BuildContext context, {
    required int current,
    required int total,
    bool textChapter = false,
  }) async {
    final host = ModalRoute.of(context);
    if (active || total < 2 || host == null || !host.isCurrent) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = _PageJumpRoute(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      onCovered: (covered) {
        if (identical(_route, covered)) dismiss();
      },
      builder: (_) => _ImagePageJump(
        current: current,
        total: total,
        textChapter: textChapter,
      ),
    );
    _route = route;
    try {
      final result = await navigator.push(route);
      return _route == route && host.isCurrent ? result : null;
    } finally {
      if (_route == route) _route = null;
    }
  }

  void dismiss() {
    final route = _route;
    _route = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }
}

// Observe the route transition itself, even if the covering route is gone
// before the dialog's next build. A covered jump must not outlive its reader.
class _PageJumpRoute extends DialogRoute<int> {
  _PageJumpRoute({
    required super.context,
    required super.themes,
    required super.builder,
    required this.onCovered,
  });

  final ValueChanged<DialogRoute<int>> onCovered;

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    super.didChangeNext(nextRoute);
    if (nextRoute != null) onCovered(this);
  }
}

/// This dialog receives page numbers only. Typing a target never mounts a
/// different page or starts an image request.
class _ImagePageJump extends StatefulWidget {
  const _ImagePageJump({
    required this.current,
    required this.total,
    required this.textChapter,
  });

  final int current;
  final int total;
  final bool textChapter;

  @override
  State<_ImagePageJump> createState() => _ImagePageJumpState();
}

class _ImagePageJumpState extends State<_ImagePageJump> {
  late final _input = TextEditingController(text: widget.current.toString());
  final _focus = FocusNode();
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _selectNumber();
  }

  @override
  void dispose() {
    _focus.dispose();
    _input.dispose();
    super.dispose();
  }

  void _selectNumber() {
    _input.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _input.text.length,
    );
  }

  int? _number() {
    final input = _input.text;
    if (input.length > 24) return null;
    // Number keyboards can differ from the app locale. Reject punctuation
    // and signs as a whole instead of silently turning e.g. 1.2 into 12.
    final zero = context.l10n.formatNumber(0).runes.first;
    var page = 0;
    for (final code in input.trim().runes) {
      final digit = switch (code) {
        >= 0x30 && <= 0x39 => code - 0x30,
        >= 0x660 && <= 0x669 => code - 0x660,
        >= 0x6f0 && <= 0x6f9 => code - 0x6f0,
        >= 0xff10 && <= 0xff19 => code - 0xff10,
        _ => code - zero,
      };
      if (digit < 0 || digit > 9) return null;
      page = page * 10 + digit;
      if (page > widget.total) return null;
    }
    return page > 0 ? page : null;
  }

  void _submit() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final page = _number();
    if (page != null) {
      Navigator.pop(context, page);
      return;
    }
    setState(() => _invalid = true);
    _focus.requestFocus();
    _selectNumber();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      insetPadding: MediaQuery.sizeOf(context).width < 360
          ? const EdgeInsets.all(Space.lg)
          : null,
      title: Text(s.imageReaderJump),
      content: TextField(
        key: widget.textChapter
            ? const Key('reader-text-jump-input')
            : const Key('reader-image-jump-input'),
        controller: _input,
        focusNode: _focus,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        textDirection: TextDirection.ltr,
        onEditingComplete: _submit,
        onChanged: (_) {
          if (_invalid) setState(() => _invalid = false);
        },
        decoration: InputDecoration(
          labelText: s.imageReaderNumber,
          helperText: s.imageReaderPage(widget.current, widget.total),
          helperMaxLines: 3,
          errorText: _invalid ? s.imageReaderRange(widget.total) : null,
          errorMaxLines: 5,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.imageReaderJump)),
      ],
    );
  }
}
