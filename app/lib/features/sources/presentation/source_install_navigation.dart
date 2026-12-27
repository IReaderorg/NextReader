import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' show sheet;

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/theme.dart' show Space;
import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart' show DownloadScope;
import '../../security/security_controller.dart' show SecurityScope;
import '../domain/registry.dart' show SourceRegistry;
import '../domain/source.dart' show SaveSelection, Source;
import '../source_services.dart' show sourcePins;
import 'browse_page.dart' show BrowsePage;

/// Only a user tap can open the freshly installed catalog. Use the registry
/// object after reload, never the install response as a browse capability.
Future<bool> offerInstalledBrowse(
  BuildContext context, {
  required SourceRegistry registry,
  required Source receipt,
  required Uri? repository,
  required SaveSelection? onSave,
}) async {
  final item = registry.find(receipt.id);
  if (item == null || !item.enabled || onSave == null) return false;
  final source = item.source;
  if (source.extractorOnly ||
      (!source.canBrowse && !source.canSearch) ||
      item.repository != repository ||
      source.sha256.isEmpty ||
      source.sha256 != receipt.sha256 ||
      source.version != receipt.version ||
      source.adult != receipt.adult ||
      source.base != receipt.base ||
      !listEquals(source.effectiveOrigins, receipt.effectiveOrigins) ||
      !listEquals(source.coverOrigins, receipt.coverOrigins)) {
    return false;
  }
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool current(BuildContext owner) =>
      identical(SecurityScope.maybeOf(owner), security) &&
      security?.sealed != true &&
      security?.coverSession == session &&
      identical(registry.find(source.id), item) &&
      identical(
        owner
            .getInheritedWidgetOfExactType<DownloadScope>()
            ?.downloads
            .registry,
        registry,
      );
  if (!current(context) || ModalRoute.of(context)?.isCurrent != true) {
    return false;
  }
  final open = await sheet<bool>(
    context,
    StreamBuilder<void>(
      stream: registry.changes,
      builder: (dialog, _) {
        final s = dialog.l10n;
        final allowed = current(dialog);
        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                allowed
                    ? s.sourceInstallSuccess(source.name)
                    : s.sourceRecoveryUnavailable,
                style: Theme.of(dialog).textTheme.titleLarge,
              ),
              const SizedBox(height: Space.md),
              OverflowBar(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(s.done),
                  ),
                  if (allowed)
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(dialog, current(dialog)),
                      icon: const Icon(Icons.explore_outlined),
                      label: Text(s.browse),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
  if (open == true &&
      context.mounted &&
      current(context) &&
      ModalRoute.of(context)?.isCurrent == true) {
    if (ReadingScope.maybeOf(context)?.incognito != true) {
      unawaited(sourcePins.recordLastUsed(source.id));
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage(sources: [source], onSave: onSave),
      ),
    );
  }
  return true;
}
