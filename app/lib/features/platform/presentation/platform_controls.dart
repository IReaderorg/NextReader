import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../platform_services.dart';

part 'download_policy_controls.dart';

/// Background download scheduling, transfer limits and OS notification
/// settings. Embeds cleanly inside Library settings without a separate route.
class DownloadPolicySection extends StatelessWidget {
  const DownloadPolicySection({super.key, this.onDownloads});

  final VoidCallback? onDownloads;

  @override
  Widget build(BuildContext context) {
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    return _DownloadControls(
      store: isAndroid
          ? AppServicesScope.maybeOf(context)?.platformSettings ??
                platformSettingsStore
          : null,
      onDownloads: onDownloads,
    );
  }
}

/// Desktop preference for opening books in a separate window.
class BookWindowPreference extends StatefulWidget {
  BookWindowPreference({PlatformSettingsStore? store})
    : store = store ?? platformSettingsStore,
      super(key: ObjectKey(store ?? platformSettingsStore));

  final PlatformSettingsStore store;

  static Widget? maybeBuild(BuildContext context) {
    if (!AppServicesScope.bookWindowsOf(context).supported) return null;
    return BookWindowPreference(
      store:
          AppServicesScope.maybeOf(context)?.platformSettings ??
          platformSettingsStore,
    );
  }

  @override
  State<BookWindowPreference> createState() => _BookWindowPreferenceState();
}

class _BookWindowPreferenceState extends State<BookWindowPreference> {
  late Future<PlatformAutomationSettings> _load = widget.store.load();
  bool _saving = false;

  Future<void> _set(bool enabled) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final latest = await widget.store.load();
      if (!mounted) return;
      final updated = latest.copyWith(openBooksInNewWindow: enabled);
      await widget.store.save(updated);
      if (mounted) _load = Future.value(updated);
    } catch (_) {
      if (mounted) notify(context, context.l10n.readerWindowUnavailable);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<PlatformAutomationSettings>(
        future: _load,
        builder: (context, state) {
          final s = context.l10n;
          if (state.hasError) {
            return ListTile(
              title: Text(s.readerWindowUnavailable),
              trailing: TextButton(
                onPressed: () => setState(() => _load = widget.store.load()),
                child: Text(s.retry),
              ),
            );
          }
          return SwitchListTile.adaptive(
            secondary: const Icon(Icons.window_rounded),
            title: Text(s.optionsNewWindow),
            subtitle: Text(s.readerWindowHint),
            value: state.data?.openBooksInNewWindow ?? false,
            onChanged: _saving || !state.hasData ? null : _set,
          );
        },
      );
}

/// Interactive deep-link parser and dispatcher embedded inside Diagnostics.
class DeepLinkTesterSection extends StatefulWidget {
  const DeepLinkTesterSection({super.key, this.onDeepLink});

  final ValueChanged<AppDeepLink>? onDeepLink;

  @override
  State<DeepLinkTesterSection> createState() => _DeepLinkTesterSectionState();
}

class _DeepLinkTesterSectionState extends State<DeepLinkTesterSection> {
  final _deepLinkCtrl = TextEditingController(text: 'omnira://book/1');
  AppDeepLink? _deepLinkPreview;

  @override
  void dispose() {
    _deepLinkCtrl.dispose();
    super.dispose();
  }

  void _handleTestDeepLink() {
    final parsed = deepLinkChannel.dispatchRaw(_deepLinkCtrl.text);
    if (parsed.kind == DeepLinkKind.oauthCallback) _deepLinkCtrl.clear();
    setState(() => _deepLinkPreview = parsed);
    if (parsed.isValid && parsed.kind != DeepLinkKind.oauthCallback) {
      widget.onDeepLink?.call(parsed);
    }
    notify(context, _destination(context.l10n, parsed));
  }

  String _destination(AppStrings strings, AppDeepLink link) =>
      switch (link.kind) {
        DeepLinkKind.book => strings.cloudLinkBook(link.bookId!),
        DeepLinkKind.reader => strings.cloudLinkReader(
          link.bookId!,
          (link.chapterIndex ?? 0) + 1,
        ),
        DeepLinkKind.tts => strings.textToSpeech,
        DeepLinkKind.addRepository => strings.cloudLinkRepo(link.repoUrl!.host),
        DeepLinkKind.settings => strings.settings,
        DeepLinkKind.community => strings.community,
        DeepLinkKind.oauthCallback => strings.cloudLegacyLink,
        DeepLinkKind.unknown => strings.cloudLinkInvalid,
      };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(s.cloudLinkTitle, icon: Icons.link_rounded),
        Material(
          color: colors.surfaceContainerLow,
          borderRadius: Space.card,
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.cloudLinkHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: Space.md),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final input = TextField(
                      key: const ValueKey('deeplink-input'),
                      controller: _deepLinkCtrl,
                      autocorrect: false,
                      enableSuggestions: false,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: s.cloudLinkInput,
                        isDense: true,
                      ),
                    );
                    final dispatch = FilledButton.tonal(
                      onPressed: _handleTestDeepLink,
                      child: Text(s.cloudDispatch),
                    );
                    if (constraints.maxWidth <
                        MediaQuery.textScalerOf(context).scale(360)) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          input,
                          const SizedBox(height: Space.sm),
                          dispatch,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: input),
                        const SizedBox(width: Space.sm),
                        dispatch,
                      ],
                    );
                  },
                ),
                if (_deepLinkPreview != null) ...[
                  const SizedBox(height: Space.sm),
                  Text(
                    _destination(s, _deepLinkPreview!),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
