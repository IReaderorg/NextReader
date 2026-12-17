import '../registry.dart';
import '../source.dart';

typedef RepositoryUpdate = ({
  InstalledSource installed,
  String version,
  SourceBatch selection,
});

/// Only offers an update to the installed module. A review is still required
/// before downloading files or granting access to any sites.
final class FindRepositoryUpdates {
  const FindRepositoryUpdates();

  List<RepositoryUpdate> call(
    Uri index,
    SourceBatch batch,
    List<InstalledSource> installed,
  ) {
    final pinned = {
      for (final entry in installed)
        if (entry.repository == index) entry.source.id: entry,
    };
    final updates = <RepositoryUpdate>[];
    for (final source in batch.sources) {
      final entry = pinned[source.id];
      if (entry == null) continue;
      final old = entry.source;
      if (old.edition?.packageName != source.edition?.packageName ||
          old.edition?.format != source.edition?.format ||
          old.script != null ||
          old.base.origin != source.base.origin ||
          old.version >= source.version) {
        continue;
      }
      updates.add((
        installed: entry,
        version: source.versionLabel,
        selection: (sources: [source], extensions: const [], rejected: 0),
      ));
    }
    for (final listing in batch.extensions) {
      final entry = pinned[listing.id];
      if (entry == null) continue;
      final old = entry.source;
      final edition = old.edition;
      if (edition == null ||
          old.script == null ||
          edition.packageName != listing.packageName ||
          edition.format != listing.format ||
          edition.initializer != listing.initializer) {
        continue;
      }
      try {
        if (listing.scriptUrl(index).origin != old.script!.url.origin) continue;
      } on FormatException {
        continue;
      }
      final newer = switch (listing.format) {
        ExtensionFormat.ireader => false,
        ExtensionFormat.ireaderJs => (listing.code ?? 0) > old.version,
        ExtensionFormat.lnreader => _newerVersion(
          listing.version,
          edition.version,
        ),
      };
      if (newer) {
        updates.add((
          installed: entry,
          version: listing.version,
          selection: (sources: const [], extensions: [listing], rejected: 0),
        ));
      }
    }
    return updates;
  }
}

/// LNReader supplies version labels, not version codes. Compare only ordered
/// numeric releases. Unrecognized labels remain available in manual review.
bool _newerVersion(String latest, String installed) {
  final numeric = RegExp(r'^v?\d+(?:\.\d+)*$');
  if (!numeric.hasMatch(latest) || !numeric.hasMatch(installed)) return false;
  List<BigInt> parts(String value) =>
      value.replaceFirst('v', '').split('.').map(BigInt.parse).toList();
  final a = parts(latest);
  final b = parts(installed);
  for (var i = 0; i < a.length || i < b.length; i++) {
    final order = (a.elementAtOrNull(i) ?? BigInt.zero).compareTo(
      b.elementAtOrNull(i) ?? BigInt.zero,
    );
    if (order != 0) return order > 0;
  }
  return false;
}
