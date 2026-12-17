import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/install_script.dart';
import '../domain/source.dart';
import 'shared.dart';

Future<bool> reviewExtension(
  BuildContext context, {
  required ExtensionListing listing,
  required Uri? repository,
  required InstallScript installer,
  bool permissionsOnly = false,
}) async =>
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => sourceAccess(
          installer.registry,
          listing,
          (_) => _ReviewPage(
            listing: listing,
            repository: repository,
            installer: installer,
            permissionsOnly: permissionsOnly,
          ),
        ),
      ),
    ) ??
    false;

class _ReviewPage extends StatefulWidget {
  const _ReviewPage({
    required this.listing,
    required this.repository,
    required this.installer,
    required this.permissionsOnly,
  });
  final ExtensionListing listing;
  final Uri? repository;
  final InstallScript installer;
  final bool permissionsOnly;
  @override
  State<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_ReviewPage> {
  final _sites = TextEditingController();
  ScriptReview? review;
  String? error;
  bool busy = false;
  bool accepted = false;

  @override
  void initState() {
    super.initState();
    if (widget.permissionsOnly) _load();
  }

  @override
  void dispose() {
    _sites.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = widget.permissionsOnly
          ? await widget.installer.permissions(widget.listing.id)
          : await widget.installer.review(widget.listing, widget.repository);
      if (!mounted) return;
      review = result;
      final previous = result.previous?.source.script;
      if (previous != null && result.sha256 == previous.sha256) {
        _sites.text = previous.origins.join('\n');
      } else if (previous != null) {
        // The active website is part of the book key. Extra origins always
        // need fresh consent when a publisher replaces the file.
        _sites.text = previous.origins.first;
      }
    } catch (e) {
      error = message(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _addWebsite(String origin) {
    final sites = _sites.text
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (sites.contains(origin)) return;
    final edited = [...sites, origin].join('\n');
    if (edited.length > 8192 || sites.length >= ScriptIdentity.maxOrigins) {
      return;
    }
    setState(() {
      _sites.text = edited;
      accepted = false;
      error = null;
    });
  }

  Future<void> _install() async {
    if (!accepted || busy || review == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final sites = _sites.text
          .split('\n')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      await widget.installer.approve(review!, sites);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = message(e);
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final file = review;
    final listing = widget.listing;
    return PopScope(
      canPop: !busy || file == null,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.permissionsOnly ? 'Website access' : 'Review extension',
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                padding: const EdgeInsets.all(Space.lg),
                children: [
                  Text(listing.name, style: type.headlineSmall),
                  const SizedBox(height: Space.xs),
                  Text(
                    '${listing.language} · v${listing.version} · ${listing.packageName}',
                    style: type.bodyMedium,
                  ),
                  const SizedBox(height: Space.lg),
                  Text('Extension file', style: type.titleMedium),
                  const SizedBox(height: Space.xs),
                  SelectableText(
                    listing.scriptUrl(widget.repository).toString(),
                    textDirection: TextDirection.ltr,
                  ),
                  if (file == null) ...[
                    const SizedBox(height: Space.lg),
                    const Text(
                      'Download the file from this publisher to check its size and fingerprint. This step won’t run or install it.',
                    ),
                    const SizedBox(height: Space.lg),
                    if (!busy)
                      FilledButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.download_outlined),
                        label: Text(
                          widget.permissionsOnly
                              ? context.l10n.retry
                              : 'Download for review',
                        ),
                      ),
                  ] else ...[
                    const SizedBox(height: Space.md),
                    Text(
                      '${(file.size / 1024).toStringAsFixed(1)} KiB · SHA-256',
                      style: type.labelLarge,
                    ),
                    SelectableText(
                      file.sha256,
                      style: type.bodySmall?.copyWith(fontFamily: 'monospace'),
                      textDirection: TextDirection.ltr,
                    ),
                    if (file.previous != null &&
                        file.previous!.source.script?.sha256 != file.sha256)
                      Text(
                        'This file differs from the installed version. Review its access before updating.',
                        style: type.bodyMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    const SizedBox(height: Space.lg),
                    Text('Website access', style: type.titleMedium),
                    const SizedBox(height: Space.sm),
                    const Text(
                      'Enter the book website first, then one additional HTTPS site per line if needed. The extension can send searches and reading requests to these sites.',
                    ),
                    const SizedBox(height: Space.md),
                    if (file.suggestions.isNotEmpty) ...[
                      const Text(
                        'Suggested by this publisher. Check each address before adding it.',
                      ),
                      const SizedBox(height: Space.sm),
                      for (final origin in file.suggestions)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton.icon(
                            onPressed:
                                busy || _sites.text.split('\n').contains(origin)
                                ? null
                                : () => _addWebsite(origin),
                            icon: const Icon(Icons.add_rounded),
                            label: Text(
                              origin,
                              textDirection: TextDirection.ltr,
                            ),
                          ),
                        ),
                      const SizedBox(height: Space.sm),
                    ],
                    TextField(
                      key: const Key('approved-sites'),
                      enabled: !busy,
                      controller: _sites,
                      minLines: 2,
                      maxLines: 5,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.multiline,
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLength: 8192,
                      decoration: const InputDecoration(
                        labelText: 'Approved websites',
                        hintText: 'https://books.example.org',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                      onChanged: (_) => setState(() {
                        accepted = false;
                        error = null;
                      }),
                    ),
                    const SizedBox(height: Space.sm),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: accepted,
                      title: const Text(
                        'I trust this publisher and approve these sites',
                      ),
                      onChanged: busy || _sites.text.trim().isEmpty
                          ? null
                          : (value) =>
                                setState(() => accepted = value ?? false),
                    ),
                    const SizedBox(height: Space.sm),
                    FilledButton(
                      onPressed: accepted && !busy ? _install : null,
                      child: Text(
                        widget.permissionsOnly
                            ? 'Save access'
                            : file.previous == null
                            ? context.l10n.install
                            : context.l10n.update,
                      ),
                    ),
                  ],
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Space.md),
                      child: Text(
                        error!,
                        style: type.bodyMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
