import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/presentation/source_site.dart';

/// Offer only an actual page from the approved catalog. Image hosts and
/// chapter keys are not website destinations. Linked chapters additionally
/// need their library revision checked by the book viewer.
Widget? readerPageSite(
  BuildContext context, {
  required SourceRegistry registry,
  required Source source,
  required Uri page,
  VoidCallback? openLinked,
}) {
  final entry = registry.find(source.id);
  if (entry == null ||
      !entry.enabled ||
      !identical(entry.source, source) ||
      source.extractorOnly ||
      !SourceSiteButton.hasPublicLocation(page) ||
      page.scheme != 'https' ||
      page.host.isEmpty ||
      page.authority.contains('@') ||
      page.hasFragment ||
      page.path.isEmpty ||
      page.path == '/' ||
      !source.effectiveOrigins.contains(page.origin)) {
    return null;
  }
  return openLinked == null
      ? SourceSiteButton(registry: registry, source: source, page: page)
      : IconButton(
          tooltip: context.l10n.bookWebsite,
          icon: const Icon(Icons.public_rounded),
          onPressed: openLinked,
        );
}
