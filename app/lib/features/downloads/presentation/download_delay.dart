import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/downloads.dart';

Future<void> showDownloadDelay(BuildContext context, DownloadPacing pacing) =>
    sheet<void>(context, _DownloadDelay(pacing));

class _DownloadDelay extends StatefulWidget {
  const _DownloadDelay(this.pacing);
  final DownloadPacing pacing;

  @override
  State<_DownloadDelay> createState() => _DownloadDelayState();
}

class _DownloadDelayState extends State<_DownloadDelay> {
  int? _saved;
  int _value = 0;
  bool _busy = false;
  DownloadIssue? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final ms = await widget.pacing.delay();
      if (mounted) {
        _saved = ms;
        // Keep the saved value for the compare-and-set, even for a legacy
        // choice below the new slider minimum. Opening never rewrites it.
        _value = ms.clamp(500, 10000);
      }
    } on DownloadException catch (error) {
      _error = error.issue;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final prior = _saved;
    if (prior == null || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.pacing.setDelay(expected: prior, milliseconds: _value);
      if (mounted) Navigator.pop(context);
    } on DownloadException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.issue;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final label = s.tuningMs(s.formatNumber(_value));
    return PopScope(
      canPop: !_busy || _saved == null,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.tuningDownloadDelay,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: Space.md),
            Text(s.tuningDownloadHint),
            if (_busy) LinearProgressIndicator(semanticsLabel: s.loading),
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _error == DownloadIssue.stale
                      ? s.tuningChanged
                      : s.downloadStorageIssue,
                ),
              )
            else if (_saved != null) ...[
              const SizedBox(height: Space.md),
              Text(label, textAlign: TextAlign.center),
              Slider.adaptive(
                label: label,
                value: _value.toDouble(),
                min: 500,
                max: 10000,
                divisions: 38,
                semanticFormatterCallback: (v) =>
                    s.tuningMs(s.formatNumber(v.round())),
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _value = v.round()),
              ),
            ],
            const SizedBox(height: Space.md),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: Space.sm,
              children: [
                TextButton(
                  onPressed: _busy && _saved != null
                      ? null
                      : () => Navigator.pop(context),
                  child: Text(s.cancel),
                ),
                if (_error != null)
                  FilledButton(onPressed: _load, child: Text(s.retry))
                else
                  FilledButton(
                    onPressed: !_busy && _saved != null && _saved != _value
                        ? _save
                        : null,
                    child: Text(s.save),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
