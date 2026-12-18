import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/registry.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'source_settings_page.dart';

/// Generates a sanitized diagnostic report for an installed external WASM source.
String buildSourceReport(InstalledSource item) {
  final source = item.source;
  final lines = <String>[
    'NextReader WASM Source Report',
    'Name: ${source.name}',
    'ID: ${source.id}',
    'Version: v${source.versionLabel}',
    'Language: ${source.language}',
    'Enabled: ${item.enabled}',
    'Base URL: ${source.base}',
    'Repository: ${item.repository?.toString() ?? 'Local .wasm file'}',
    'Approved Origins: ${source.effectiveOrigins.join(', ')}',
    if (source.coverOrigins.isNotEmpty)
      'Cover Origins: ${source.coverOrigins.join(', ')}',
    if (source.sha256.isNotEmpty) 'SHA-256: ${source.sha256}',
  ];
  return lines.join('\n');
}

/// Interactive Source Report, Cookie/WebView status, and Recovery sheet.
Future<void> showSourceReportSheet(
  BuildContext context,
  InstalledSource item,
) => sheet<void>(context, _SourceReportSheet(item: item));

class _SourceReportSheet extends StatefulWidget {
  const _SourceReportSheet({required this.item});
  final InstalledSource item;

  @override
  State<_SourceReportSheet> createState() => _SourceReportSheetState();
}

class _SourceReportSheetState extends State<_SourceReportSheet> {
  bool _busy = false;
  String? _status;

  Future<void> _copyReport() async {
    await Clipboard.setData(
      ClipboardData(text: buildSourceReport(widget.item)),
    );
    if (mounted) notify(context, 'Source report copied to clipboard.');
  }

  Future<void> _recoverFromRepository() async {
    final repo = widget.item.repository;
    if (repo == null) return;
    setState(() {
      _busy = true;
      _status = 'Fetching repository index from ${repo.host}…';
    });
    try {
      final index = await wasmBackend.fetchRepositoryIndex(repo);
      final match = index.sources
          .where((e) => e.id == widget.item.source.id)
          .firstOrNull;
      if (!mounted) return;
      if (match == null) {
        setState(() {
          _busy = false;
          _status =
              '${widget.item.source.name} is no longer listed in ${repo.host}.';
        });
        return;
      }
      setState(() => _busy = false);
      final ok = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => AddSourcePage(repository: repo, initialIndex: index),
        ),
      );
      if (mounted && ok == true) {
        await sourceRegistry.reload();
        if (mounted) {
          setState(
            () => _status = 'Reinstalled ${widget.item.source.name} cleanly.',
          );
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Could not reach ${repo.host} to recover this source.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.item.source;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final stale = source.sha256.isEmpty;

    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Source report',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy source report',
                icon: const Icon(Icons.copy_rounded),
                onPressed: _copyReport,
              ),
            ],
          ),
          Text(
            '${source.name} · v${source.versionLabel} · ${source.language.toUpperCase()}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Space.md),
          Card(
            color: colors.surfaceContainerLow,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                buildSourceReport(widget.item),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
          if (stale) ...[
            const SizedBox(height: Space.sm),
            Text(
              'This package is missing a verified SHA-256 fingerprint. Recover or reinstall it from its repository.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
            ),
          ],
          if (_status != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              _status!,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.primary),
            ),
          ],
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _copyReport,
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copy report'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => SourceSettingsPage(source: source),
                        ),
                      ),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('Source settings'),
              ),
              if (widget.item.repository != null)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _recoverFromRepository,
                  icon: const Icon(Icons.healing_rounded, size: 18),
                  label: const Text('Recover / reinstall'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
