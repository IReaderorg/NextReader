part of 'source_settings_page.dart';

// These fields belong to the host. A guest label cannot change the wording
// of the review, and a guest preference never becomes a playback permission.
extension _PreferenceDisplay on SourcePreference {
  ({int slot, bool media})? get playback => kind != SourcePreferenceKind.text
      ? null
      : switch (key) {
          '@reader.playback.1.manifest' => (slot: 1, media: false),
          '@reader.playback.1.media' => (slot: 1, media: true),
          '@reader.playback.2.manifest' => (slot: 2, media: false),
          '@reader.playback.2.media' => (slot: 2, media: true),
          _ => null,
        };

  String titleFor(AppStrings s) => switch (playback) {
    (slot: final slot, media: false) => s.sourcePlaybackService(slot),
    (slot: final slot, media: true) => s.sourcePlaybackMedia(slot),
    null => label,
  };

  String? hintFor(AppStrings s) => switch (playback?.media) {
    false => s.sourcePlaybackManifestHint,
    true => s.sourcePlaybackMediaHint,
    null => hint,
  };
}

extension PlaybackPreferenceStatus on SourcePreferences {
  bool get needsPlaybackService {
    final slots = items.where(
      (field) => field.visible && field.playback?.media == false,
    );
    return slots.isNotEmpty && slots.every((field) => field.values.isEmpty);
  }
}

class _PreferenceFields extends StatelessWidget {
  const _PreferenceFields({
    required this.items,
    required this.source,
    required this.registry,
    required this.backend,
    required this.saving,
    required this.onChange,
  });

  final List<SourcePreference> items;
  final Source source;
  final SourceRegistry registry;
  final WasmSourceBackend backend;
  final bool saving;
  final void Function(SourcePreference item, [List<String>? values]) onChange;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final sections = <Widget>[];
    var rows = <Widget>[];
    SourcePreference? group;
    void finishGroup() {
      if (rows.isEmpty) return;
      if (group case final header?) {
        sections.add(SectionHeader(header.label));
        if (header.hint case final hint?) {
          sections.add(
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                Space.lg,
                0,
                Space.lg,
                Space.sm,
              ),
              child: Text(hint),
            ),
          );
        }
      }
      sections.add(SettingsGroup(children: rows));
      rows = [];
    }

    var hasGuestFields = false;
    for (final item in items) {
      if (!item.visible) continue;
      if (item.kind == SourcePreferenceKind.group) {
        finishGroup();
        group = item;
      } else {
        final playback = item.playback;
        if (playback == null) {
          hasGuestFields = true;
        } else if (!playback.media) {
          finishGroup();
          group = null;
        }
        rows.add(_field(context, item));
      }
    }
    finishGroup();
    if (sections.isEmpty) return Text(s.sourcePreferenceNone);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasGuestFields) ...[
          Text(s.sourcePreferenceHint),
          const SizedBox(height: Space.md),
        ],
        ...sections,
      ],
    );
  }

  Widget _field(BuildContext context, SourcePreference item) {
    final s = context.l10n;
    final kind = item.kind;
    final hint = [
      ?item.hintFor(s),
      if (item.requiredValue) s.sourcePreferenceRequired,
    ];
    if (kind == SourcePreferenceKind.toggle) {
      return SwitchListTile(
        title: Text(item.label),
        subtitle: hint.isEmpty ? null : Text(hint.join('\n')),
        value: item.values.singleOrNull == 'true',
        onChanged: saving
            ? null
            : (value) => onChange(item, [value.toString()]),
      );
    }
    if (kind == SourcePreferenceKind.login ||
        kind == SourcePreferenceKind.secret) {
      final secret = kind == SourcePreferenceKind.secret;
      final entry = registry.find(source.id);
      final origin = item.origin;
      final security = SecurityScope.maybeOf(context);
      final reading = ReadingScope.maybeOf(context);
      String? unavailable;
      if (secret && kIsWeb) {
        unavailable = s.sourceAccessNative;
      } else if (backend is! SourceRequestControls ||
          entry == null ||
          !entry.enabled ||
          !identical(entry.source, source) ||
          source.sha256.length != 64 ||
          !source.effectiveOrigins.contains(origin)) {
        unavailable = s.sourcePreferenceAccessUnavailable;
      } else if (security == null ||
          security.sealed ||
          reading?.incognito != false) {
        unavailable = s.sourceAccessPrivate;
      }
      return ListTile(
        leading: Icon(
          secret ? Icons.key_outlined : Icons.account_circle_outlined,
        ),
        title: Text(item.label),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (origin != null) Text(origin, textDirection: TextDirection.ltr),
            Text(
              unavailable ??
                  (secret
                      ? s.sourcePreferenceSecret
                      : s.sourceAccountPreference),
            ),
            if (item.hint case final text?) Text(text),
          ],
        ),
        trailing: unavailable == null
            ? const Icon(Icons.shield_outlined)
            : null,
        enabled: !saving && unavailable == null,
        onTap: saving || unavailable != null ? null : () => onChange(item),
      );
    }
    final value = switch (kind) {
      SourcePreferenceKind.text => item.values.singleOrNull ?? '',
      SourcePreferenceKind.slider => s.formatNumber(
        int.parse(item.values.single),
      ),
      _ => [
        for (final choice in item.choices)
          if (item.values.contains(choice.key)) choice.label,
      ].join(' · '),
    };
    final playback = item.playback;
    return ActionTile(
      icon: switch (kind) {
        SourcePreferenceKind.text when playback != null =>
          playback.media ? Icons.public_rounded : Icons.dns_outlined,
        SourcePreferenceKind.text => Icons.edit_outlined,
        SourcePreferenceKind.multi => Icons.checklist_rounded,
        SourcePreferenceKind.slider => Icons.tune_rounded,
        SourcePreferenceKind.language => Icons.translate_rounded,
        SourcePreferenceKind.region => Icons.public_rounded,
        SourcePreferenceKind.quality => Icons.high_quality_outlined,
        SourcePreferenceKind.server => Icons.dns_outlined,
        _ => Icons.radio_button_checked_rounded,
      },
      title: item.titleFor(s),
      subtitle: [
        if (value.isEmpty)
          s.safeSettingsBlank
        else
          playback == null ? value : '\u2066$value\u2069',
        ...hint,
      ].join('\n'),
      onTap: saving ? null : () => onChange(item),
    );
  }
}

class _PreferenceEditor extends StatefulWidget {
  const _PreferenceEditor(this.item);
  final SourcePreference item;

  @override
  State<_PreferenceEditor> createState() => _PreferenceEditorState();
}

class _PreferenceEditorState extends State<_PreferenceEditor> {
  late final _selected = widget.item.values.toSet();
  late final _text = TextEditingController(
    text: widget.item.values.singleOrNull,
  );
  late int _number = int.parse(widget.item.values.single);

  @override
  void dispose() {
    if (widget.item.kind == SourcePreferenceKind.text) _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final text = item.kind == SourcePreferenceKind.text;
    final playback = item.playback;
    final slider = item.kind == SourcePreferenceKind.slider;
    final multi = item.kind == SourcePreferenceKind.multi;
    final values = text
        ? [if (_text.text.isNotEmpty) _text.text]
        : slider
        ? [_number.toString()]
        : _selected.toList();
    final tooLong = text && _text.text.runes.length > item.limit!;
    final canSave =
        !tooLong &&
        (!item.requiredValue || values.isNotEmpty) &&
        !listEquals(values, item.values);
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      children: [
        Text(item.titleFor(s), style: type.titleLarge),
        if (item.hintFor(s) case final hint?) Text(hint),
        if (item.requiredValue)
          Text(s.sourcePreferenceRequired, style: type.labelLarge),
        const SizedBox(height: Space.md),
        if (text) ...[
          if (playback == null) ...[
            Text(s.sourcePreferenceHint),
            const SizedBox(height: Space.md),
          ],
          TextField(
            controller: _text,
            keyboardType: playback == null ? null : TextInputType.url,
            textDirection: playback == null ? null : TextDirection.ltr,
            maxLength: item.limit,
            maxLengthEnforcement: MaxLengthEnforcement.none,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: s.safeSettingsValue,
              errorText: tooLong ? s.sourcePreferenceInvalid : null,
            ),
          ),
        ] else if (slider) ...[
          Text(
            s.formatNumber(_number),
            textAlign: TextAlign.center,
            style: type.titleMedium,
          ),
          Slider(
            min: item.min!.toDouble(),
            max: item.max!.toDouble(),
            divisions: (item.max! - item.min!) ~/ item.step!,
            label: s.formatNumber(_number),
            semanticFormatterCallback: (value) => s.formatNumber(value.round()),
            value: _number.toDouble(),
            onChanged: (value) => setState(() => _number = value.round()),
          ),
        ] else if (multi) ...[
          Text(s.sourcePreferenceChoices(item.limit!)),
          for (final choice in item.choices)
            CheckboxListTile(
              title: Text(choice.label),
              value: _selected.contains(choice.key),
              onChanged:
                  _selected.length >= item.limit! &&
                      !_selected.contains(choice.key)
                  ? null
                  : (checked) => setState(() {
                      if (checked == true) {
                        _selected.add(choice.key);
                      } else {
                        _selected.remove(choice.key);
                      }
                    }),
            ),
        ] else
          RadioGroup<String>(
            groupValue: _selected.singleOrNull,
            onChanged: (value) => setState(() {
              _selected.clear();
              if (value != null) _selected.add(value);
            }),
            child: Column(
              children: [
                for (final choice in item.choices)
                  RadioListTile<String>(
                    value: choice.key,
                    title: Text(choice.label),
                  ),
              ],
            ),
          ),
        if (!slider && !item.requiredValue && values.isNotEmpty)
          TextButton(
            onPressed: () => setState(() {
              if (text) _text.clear();
              _selected.clear();
            }),
            child: Text(s.clear),
          ),
        const SizedBox(height: Space.md),
        FilledButton(
          onPressed: canSave ? () => Navigator.pop(context, values) : null,
          child: Text(s.save),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
      ],
    );
  }
}
