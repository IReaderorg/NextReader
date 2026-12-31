import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';

import '../../../l10n/app_strings.dart';

/// Shared editor dialog for per-source or global custom User-Agent overrides.
/// Returns `null` on cancel, `''` on reset to default, or the sanitized custom UA.
Future<String?> showUserAgentDialog(
  BuildContext context, {
  required String title,
  required String initialValue,
  required String defaultValue,
}) => showDialog<String>(
  context: context,
  builder: (_) => _UserAgentDialog(
    title: title,
    initialValue: initialValue,
    defaultValue: defaultValue,
  ),
);

class _UserAgentDialog extends StatefulWidget {
  const _UserAgentDialog({
    required this.title,
    required this.initialValue,
    required this.defaultValue,
  });

  final String title;
  final String initialValue;
  final String defaultValue;

  @override
  State<_UserAgentDialog> createState() => _UserAgentDialogState();
}

class _UserAgentDialogState extends State<_UserAgentDialog> {
  static const _presets = <(String, String)>[
    (
      'Chrome 131',
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    ),
    (
      'Chrome 135',
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36',
    ),
    (
      'Chrome Android',
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.6778.200 Mobile Safari/537.36',
    ),
    (
      'Safari iOS',
      'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1',
    ),
  ];

  late final _controller = TextEditingController(text: widget.initialValue);
  bool _invalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.length > 512 ||
        trimmed.codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.networkAgentHint),
          const SizedBox(height: Space.md),
          TextField(
            controller: _controller,
            maxLines: 3,
            minLines: 1,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: s.networkAgent,
              hintText: widget.defaultValue,
            ),
            onChanged: (_) {
              if (_invalid) setState(() => _invalid = false);
            },
          ),
          if (_invalid) ...[
            const SizedBox(height: Space.xs),
            Text(
              s.networkAgentInvalid,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final (label, ua) in _presets)
                ActionChip(
                  label: Text(label),
                  onPressed: () => setState(() {
                    _controller.text = ua;
                    _invalid = false;
                  }),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: Text(s.networkAgentReset),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.save)),
      ],
    );
  }
}
