import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';

export 'package:nextreader/design/controls.dart' show notify;

String message(Object? error) => switch (error) {
  SourceFailure failure => failure.message,
  FormatException() => 'Use a valid HTTPS address or a UTF-8 JSON source file.',
  _ => 'Couldn’t finish this action. Try again or check the source rules.',
};

String sourceSubtitle(Source source) => [
  source.base.host,
  source.language,
  'v${source.versionLabel}',
  if (source.edition?.adult == true) '18+',
].join(' · ');

/// A page may outlive the authorization that populated it. Check again when
/// privacy changes, including while a second route covers this one.
Widget sourceAccess(
  SourceRegistry registry,
  ExtensionListing? edition,
  WidgetBuilder build,
) {
  if (edition?.adult != true) return Builder(builder: build);
  return StreamBuilder<void>(
    stream: registry.changes,
    builder: (context, _) =>
        registry.allows(edition) ? build(context) : const ClosedSource(),
  );
}

class ClosedSource extends StatelessWidget {
  const ClosedSource({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.l10n.adultContentLock)),
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SourceMessage(
            context.l10n.requireAuthenticationForAdultSources,
            icon: Icons.lock_outline,
          ),
          const AdultAccessButton(),
        ],
      ),
    ),
  );
}

class SourceMessage extends StatelessWidget {
  const SourceMessage(
    this.text, {
    super.key,
    this.retry,
    this.icon = Icons.cloud_off_outlined,
  });
  final String text;
  final VoidCallback? retry;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      vertical: Space.section,
      horizontal: Space.page,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: Space.md),
        Text(text, textAlign: TextAlign.center),
        if (retry != null)
          TextButton(onPressed: retry, child: const Text('Try again')),
      ],
    ),
  );
}

class SourceBody extends StatelessWidget {
  const SourceBody({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: child,
      ),
    ),
  );
}
