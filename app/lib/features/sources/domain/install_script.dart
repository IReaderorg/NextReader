import 'dart:typed_data';

import 'registry.dart';
import 'source.dart';

abstract interface class ScriptRepository {
  Future<Uint8List> fetch(Uri url);
  Future<void> save(ScriptIdentity identity, Uint8List bytes);
  Future<String> readScript(Source source);
  Future<void> collect(Set<String> keep);
}

/// The review owns a private copy. A repository changing after review cannot
/// substitute a different script on the install button.
final class ScriptReview {
  ScriptReview._(
    this.listing,
    this.repository,
    this.url,
    this.sha256,
    this.previous,
    this._bytes, [
    this.suggestions = const [],
  ]);
  final List<String> suggestions;
  final ExtensionListing listing;
  final Uri? repository;
  final Uri url;
  final String sha256;
  final InstalledSource? previous;
  final Uint8List? _bytes;
  int get size => _bytes?.length ?? previous!.source.script!.size;
}

class InstallScript {
  InstallScript(
    this.registry,
    this.files, {
    required this.digest,
    required this.available,
    this.inspectSites,
  });
  final SourceRegistry registry;
  final ScriptRepository files;
  final Future<String> Function(Uint8List) digest;
  final Future<bool> Function() available;
  final Future<List<String>> Function(Uint8List)? inspectSites;
  bool _writing = false;

  void _checkRating(ExtensionListing listing) {
    if (!registry.allows(listing)) {
      throw const SourceFailure('This source is hidden in Security & privacy.');
    }
  }

  Future<ScriptReview> review(ExtensionListing listing, Uri? repository) async {
    final Uri url;
    try {
      url = listing.scriptUrl(repository);
    } on FormatException {
      throw const SourceFailure(
        'Open the original extension index to review this bundle.',
      );
    }
    await registry.load();
    _checkRating(listing);
    final old = registry.find(listing.id);
    if (old != null &&
        (old.repository != repository ||
            old.source.edition?.format != listing.format ||
            old.source.edition?.packageName != listing.packageName ||
            old.source.script?.url.origin != url.origin)) {
      throw const SourceFailure(
        'A different source already uses this ID. Check its publisher first.',
      );
    }
    if (!await available()) {
      throw const SourceFailure(
        'The isolated extension worker is unavailable on this device.',
      );
    }
    _checkRating(listing);
    final bytes = Uint8List.fromList(await files.fetch(url))
        .asUnmodifiableView();
    if (bytes.isEmpty || bytes.length > ScriptIdentity.maxBytes) {
      throw const SourceFailure('Invalid extension file size.');
    }
    final hash = await digest(bytes);
    _checkRating(listing);
    final hints = <String>{
      ?listing.websiteHint,
      ...?await inspectSites?.call(bytes),
    };
    _checkRating(listing);
    return ScriptReview._(
      listing,
      repository,
      url,
      hash,
      old,
      bytes,
      List.unmodifiable(hints.take(4)),
    );
  }

  Future<ScriptReview> permissions(String id) async {
    await registry.load();
    final entry = registry.find(id);
    final identity = entry?.source.script;
    if (entry == null || identity == null || entry.source.edition == null) {
      throw const SourceFailure('This extension was removed.');
    }
    return ScriptReview._(
      entry.source.edition!,
      entry.repository,
      identity.url,
      identity.sha256,
      entry,
      null,
    );
  }

  void _recheck(ScriptReview review) {
    _checkRating(review.listing);
    if (!identical(registry.find(review.listing.id), review.previous)) {
      throw const SourceFailure('The source changed. Review it again.');
    }
  }

  Future<Source> approve(ScriptReview review, List<String> websites) async {
    if (_writing) {
      throw const SourceFailure('Another installation is in progress.');
    }
    _writing = true;
    try {
      _recheck(review);
      if (!await available()) {
        throw const SourceFailure('Isolated worker unavailable.');
      }
      final identity = ScriptIdentity(
        size: review.size,
        sha256: review.sha256,
        url: review.url,
        origins: [
          for (final raw in websites)
            scriptEndpoint(
              raw.trim().replaceFirst(RegExp(r'/$'), ''),
              grant: true,
            ).origin,
        ],
      );
      final source = Source.scripted(
        review.listing,
        identity,
        repository: review.repository,
      );
      _recheck(review);
      if (review._bytes case final bytes?) {
        await files.save(identity, bytes);
      } else {
        await files.readScript(review.previous!.source);
      }
      _recheck(review);
      await registry.install([source], review.repository);
      return source;
    } on FormatException {
      throw const SourceFailure(
        'Enter distinct public HTTPS sites without paths, ports or sign-in details.',
      );
    } finally {
      await _collect();
      _writing = false;
    }
  }

  Future<void> uninstall(String id) async {
    if (_writing) {
      throw const SourceFailure('Another installation is in progress.');
    }
    _writing = true;
    try {
      await registry.remove(id);
      await _collect();
    } finally {
      _writing = false;
    }
  }

  Future<void> _collect() async {
    try {
      await files.collect(registry.scriptDigests);
    } catch (_) {
      // A failure to remove an unreferenced cache entry cannot undo a
      // completed registry change. Retry on the next installation or removal.
    }
  }
}
