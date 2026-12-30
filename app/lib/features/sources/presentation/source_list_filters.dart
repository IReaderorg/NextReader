import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart' show ActionTile, sheet;
import '../../../design/mira.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import 'source_health_section.dart' show sourceHealthLabel;

const _types = [
  'novel',
  'manga',
  'manhwa',
  'manhua',
  'movie',
  'series',
  'anime',
  'audio',
];

String _typeLabel(AppStrings s, String type) => switch (type) {
  'novel' => s.presetNovel,
  'manga' => s.presetManga,
  'manhwa' => s.providerManhwa,
  'manhua' => s.providerManhua,
  'movie' => s.providerMovie,
  'series' => s.providerSeries,
  'anime' => s.artModelsAnime,
  'audio' => s.savedMediaAudio,
  _ => s.unknown,
};

String? sourceTypesLabel(AppStrings s, List<String> types) => types.isEmpty
    ? null
    : types.map((type) => _typeLabel(s, type)).toSet().join(' · ');

// Some language variants share a localized group name.
String _languageLabel(AppStrings s, String code) =>
    {s.sourceInstallLanguage(code), code.toUpperCase()}.join(' · ');

enum SourceListStatus {
  enabled,
  disabled,
  installed,
  notInstalled,
  update;

  String label(AppStrings s) => switch (this) {
    enabled => s.enabled,
    disabled => s.disabled,
    installed => s.installed,
    notInstalled => s.sourceHubNotInstalled,
    update => s.sourceInstallUpdates,
  };
}

/// View state only. The engine supplies the media types and health of the
/// installed revision. Neither a folder nor the presence of a player is a type.
class SourceListFilters {
  const SourceListFilters({this.type, this.language, this.status, this.health});

  final String? type, language, health;
  final SourceListStatus? status;

  bool get active =>
      type != null || language != null || status != null || health != null;

  bool matches(
    List<String> types,
    String code,
    SourceListStatus? state, {
    String? healthState,
  }) =>
      (type == null || types.contains(type)) &&
      (language == null || code.toLowerCase() == language) &&
      (status == null ||
          status == state ||
          status == SourceListStatus.installed &&
              state == SourceListStatus.update) &&
      (health == null || health == (healthState ?? 'unknown'));
}

/// Only mounted when the filtered list has no rows. Mira can collapse fully.
class SourceListEmpty extends StatelessWidget {
  const SourceListEmpty(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Mira(pose: MiraPose.confused, size: 92),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SourceFilterButton extends StatelessWidget {
  const SourceFilterButton({
    super.key,
    required this.registry,
    required this.value,
    required this.languages,
    required this.onChanged,
    this.healthStates,
  });

  final SourceRegistry registry;
  final SourceListFilters value;
  final Iterable<String> languages;
  // Repository releases have no local observation until installed.
  final Iterable<String?>? healthStates;
  final ValueChanged<SourceListFilters>? onChanged;

  Future<void> _edit(BuildContext context) async {
    final snapshot = registry.entries;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    SourceFilterButton? current() {
      if (!context.mounted ||
          !identical(security, SecurityScope.maybeOf(context)) ||
          security?.sealed == true ||
          security?.coverSession != session ||
          !identical(snapshot, registry.entries)) {
        return null;
      }
      // A stateless element can stay mounted while the list is rebound.
      final owner = context.widget;
      if (owner is! SourceFilterButton ||
          !identical(owner.registry, registry) ||
          !identical(owner.value, value) ||
          owner.onChanged == null) {
        return null;
      }
      return owner;
    }

    if (current() == null || route?.isCurrent != true) return;
    var type = value.type;
    var language = value.language;
    var status = value.status;
    var health = value.health;
    final statuses = healthStates == null
        ? const [
            SourceListStatus.installed,
            SourceListStatus.notInstalled,
            SourceListStatus.update,
          ]
        : const [SourceListStatus.enabled, SourceListStatus.disabled];
    // Type and status changes do not need a pass over every language.
    late final codes = {
      for (final code in languages)
        if (code.isNotEmpty) code.toLowerCase(),
      ?language,
    }.toList()..sort();
    final states = {
      for (final state in healthStates ?? const <String?>[]) state ?? 'unknown',
      ?health,
    };

    Widget? unavailable(BuildContext dialog) {
      if (SecurityScope.maybeOf(dialog)?.sealed != true && current() != null) {
        return null;
      }
      return ListTile(
        title: Text(dialog.l10n.sourceRecoveryUnavailable),
        trailing: const CloseButton(),
      );
    }

    // A dropdown lays out every option in its closed IndexedStack. Keep only
    // the chosen label here and build localized rows as the picker scrolls.
    Future<String?> pickLanguage(BuildContext context) => sheet<String>(
      context,
      StreamBuilder<void>(
        stream: registry.changes,
        builder: (dialog, _) {
          if (unavailable(dialog) case final message?) return message;
          final s = dialog.l10n;
          return ListView.builder(
            itemCount: codes.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return ListTile(
                  title: Semantics(header: true, child: Text(s.language)),
                  trailing: const CloseButton(),
                );
              }
              final code = index == 1 ? null : codes[index - 2];
              final selected = language == code;
              return ListTile(
                minTileHeight: Space.target,
                selected: selected,
                title: Text(code == null ? s.all : _languageLabel(s, code)),
                trailing: selected ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.pop(dialog, code ?? ''),
              );
            },
          );
        },
      ),
    );

    final result = await sheet<SourceListFilters>(
      context,
      StreamBuilder<void>(
        stream: registry.changes,
        builder: (dialog, _) {
          if (unavailable(dialog) case final message?) return message;
          final s = dialog.l10n;
          return StatefulBuilder(
            builder: (context, setDraft) {
              final text = Theme.of(context).textTheme;
              Widget group<T extends Object>(
                String label,
                Map<T, String> options,
                T? selected,
                ValueChanged<T?> select,
              ) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(label, style: text.titleSmall),
                  ),
                  Wrap(
                    spacing: Space.sm,
                    children: [
                      for (final option in <T?, String>{
                        null: s.all,
                        ...options,
                      }.entries)
                        ChoiceChip(
                          label: Text(option.value),
                          selected: option.key == selected,
                          onSelected: (_) => setDraft(() => select(option.key)),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                ],
              );

              return SingleChildScrollView(
                padding: Space.sheet,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(s.filters, style: text.titleLarge),
                    const SizedBox(height: Space.lg),
                    group<String>(
                      s.tuningStyle,
                      {for (final token in _types) token: _typeLabel(s, token)},
                      type,
                      (next) => type = next,
                    ),
                    ActionTile(
                      icon: Icons.language_rounded,
                      title: s.language,
                      subtitle: language == null
                          ? s.all
                          : _languageLabel(s, language!),
                      onTap: () async {
                        final next = await pickLanguage(context);
                        if (!context.mounted ||
                            next == null ||
                            current() == null) {
                          return;
                        }
                        setDraft(() => language = next.isEmpty ? null : next);
                      },
                    ),
                    const SizedBox(height: Space.lg),
                    group<SourceListStatus>(
                      s.status,
                      {for (final item in statuses) item: item.label(s)},
                      status,
                      (next) => status = next,
                    ),
                    if (healthStates != null)
                      group<String>(
                        s.sourceHealth,
                        {
                          for (final state in states)
                            state: sourceHealthLabel(s, state),
                        },
                        health,
                        (next) => health = next,
                      ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: Space.sm,
                      children: [
                        TextButton(
                          onPressed: () =>
                              Navigator.pop(context, const SourceListFilters()),
                          child: Text(s.clearFilters),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(
                            context,
                            SourceListFilters(
                              type: type,
                              language: language,
                              status: status,
                              health: health,
                            ),
                          ),
                          child: Text(s.apply),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
    if (result != null && route?.isCurrent == true) {
      current()?.onChanged?.call(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final label = [
      s.filters,
      if (value.type case final type?) _typeLabel(s, type),
      if (value.language case final code?) _languageLabel(s, code),
      ?value.status?.label(s),
      if (value.health case final state?) sourceHealthLabel(s, state),
    ].join(' · ');
    return InputChip(
      avatar: const Icon(Icons.filter_list_rounded),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      selected: value.active,
      showCheckmark: false,
      tooltip: label,
      onPressed: onChanged == null ? null : () => _edit(context),
      deleteButtonTooltipMessage: s.clearFilters,
      onDeleted: value.active && onChanged != null
          ? () => onChanged!(const SourceListFilters())
          : null,
    );
  }
}
