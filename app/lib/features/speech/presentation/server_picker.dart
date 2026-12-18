import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/speech_server.dart';

String engineName(ServerKind kind) => switch (kind) {
  ServerKind.gradio => 'Gradio',
  ServerKind.coqui => 'Coqui',
};

Future<bool> confirmSynthesis(BuildContext context, SpeechServer server) async {
  final labels = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('Play with ${engineName(server.kind)}?'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  server.service.toString(),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'This server will receive short passages from this book, including chapters you skip to or play automatically. It may keep a copy. Stop playback to end sharing.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(labels.play),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> showServerPicker(
  BuildContext context, {
  required SpeechServer? current,
  required ValueChanged<SpeechServer?> onChanged,
}) =>
    sheet<void>(context, _ServerPicker(current: current, onChanged: onChanged));

class _ServerPicker extends StatefulWidget {
  const _ServerPicker({required this.current, required this.onChanged});
  final SpeechServer? current;
  final ValueChanged<SpeechServer?> onChanged;
  @override
  State<_ServerPicker> createState() => _ServerPickerState();
}

class _ServerPickerState extends State<_ServerPicker> {
  late final _address = TextEditingController(
    text: widget.current?.service.origin,
  );
  late final _speaker = TextEditingController(text: widget.current?.speaker);
  late final _language = TextEditingController(text: widget.current?.language);
  late final _api = TextEditingController(
    text: widget.current?.kind == ServerKind.gradio
        ? widget.current!.service.pathSegments.last
        : '',
  );
  late final _parameters = TextEditingController(
    text: widget.current?.kind == ServerKind.gradio
        ? jsonEncode(widget.current!.parameters)
        : '["{text}"]',
  );
  late final _index = TextEditingController(
    text: '${widget.current?.output ?? 0}',
  );
  late bool _legacy = widget.current?.legacy ?? false;
  late ServerKind? _kind = widget.current?.kind;
  String? _error;

  @override
  void dispose() {
    for (final field in [
      _address,
      _speaker,
      _language,
      _api,
      _parameters,
      _index,
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  void _save() {
    try {
      final selected = switch (_kind) {
        null => null,
        ServerKind.coqui => SpeechServer.coqui(
          _address.text,
          speaker: _speaker.text,
          language: _language.text,
        ),
        ServerKind.gradio => SpeechServer.gradio(
          _address.text,
          name: _api.text,
          parameters: _parameters.text,
          output: int.tryParse(_index.text) ?? -1,
          legacy: _legacy,
        ),
      };
      widget.onChanged(selected);
      Navigator.of(context).pop();
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    TextInputType? type,
    String? hint,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextField(
        key: controller == _address ? const ValueKey('speech-address') : null,
        controller: controller,
        textDirection: TextDirection.ltr,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: type,
        decoration: InputDecoration(
          labelText: label,
          helperText: hint,
          helperMaxLines: 4,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  labels.ttsEngine,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const CloseButton(),
            ],
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final kind in [null, ...ServerKind.values])
                ChoiceChip(
                  label: Text(
                    kind == null ? labels.systemDefault : engineName(kind),
                  ),
                  selected: _kind == kind,
                  onSelected: (_) => setState(() {
                    _kind = kind;
                    _error = null;
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_kind != null) ...[
            const Text(
              'Use a server you trust. Choose HTTPS or HTTP on this device. No sign-in, access keys or redirects.',
            ),
            _field(
              _address,
              labels.serverUrl,
              type: TextInputType.url,
              hint: 'Base URL only. Audio must be a 16-bit PCM WAV.',
            ),
            if (_kind == ServerKind.coqui) ...[
              _field(
                _speaker,
                'Speaker ID',
                hint: 'Optional for multi-speaker models',
              ),
              _field(
                _language,
                labels.language,
                hint: 'Optional language code',
              ),
            ] else ...[
              _field(_api, labels.apiName),
              _field(
                _parameters,
                'Inputs',
                hint: 'JSON array in API order. Use "{text}" once.',
              ),
              _field(
                _index,
                labels.audioOutputIndex,
                type: TextInputType.number,
                hint: '0 for the first output',
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Legacy Gradio endpoint'),
                subtitle: Text(_legacy ? '/call/…' : '/gradio_api/call/…'),
                value: _legacy,
                onChanged: (v) => setState(() => _legacy = v),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'This choice lasts while the player is open. You’ll confirm before sending text.',
              style: theme.textTheme.bodySmall,
            ),
          ] else
            const Text(
              'Use installed voices and language settings on this device.',
            ),
          if (_error case final error?)
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: Text(labels.save)),
        ],
      ),
    );
  }
}
