import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/registry.dart';
import '../domain/source.dart';
import 'source_codec.dart';

class PreferenceStore implements SourceRepository, SourceVisibilityStore {
  static const _adultKey = 'sources.showAdult.v1';

  @override
  Future<bool> loadShowAdult() async =>
      (await SharedPreferences.getInstance()).get(_adultKey) == true;

  @override
  Future<void> saveShowAdult(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (await prefs.setBool(_adultKey, value)) return;
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
    await prefs.reload();
    throw const SourceFailure('Could not save source visibility.');
  }

  static const _key = 'sources.v1';

  @override
  Future<List<InstalledSource>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    final record = jsonDecode(raw) as Json;
    final origins = record['repositories'] as Json;
    Uri? repository(String id) =>
        origins[id] == null ? null : sourceUrl(origins[id] as String);
    final rawRules = record['rules'] as String;
    final rules = rawRules == '[]' ? null : decodeSources(rawRules);
    final sources = [
      ...?rules?.sources,
      for (final grant in (record['scripts'] as List<Object?>? ?? const []))
        _readScript(grant as Json, repository(grant['id'] as String)),
    ];
    if (sources.length > 500 ||
        sources.map((s) => s.id).toSet().length != sources.length ||
        (rules != null &&
            (rules.rejected > 0 || rules.extensions.isNotEmpty))) {
      throw const SourceFailure('Cannot read the saved sources.');
    }
    final disabled = (record['disabled'] as List<Object?>).toSet();
    return [
      for (final source in sources)
        InstalledSource(
          source,
          repository(source.id),
          !disabled.contains(source.id),
        ),
    ];
  }

  // Only this local store understands grants. The public repository decoder
  // treats the same listing as an inert extension, even if it embeds a digest.
  Source _readScript(Json row, Uri? repository) {
    final listing = decodeSources(jsonEncode(row['listing'])).extensions.single;
    if (listing.id != row['id']) {
      throw const FormatException('Extension ID changed.');
    }
    return Source.scripted(
      listing,
      ScriptIdentity(
        sha256: row['sha256'] as String,
        size: row['size'] as int,
        url: sourceUrl(row['url'] as String),
        origins: (row['sites'] as List<Object?>).cast<String>(),
      ),
      repository: repository,
    );
  }

  Json _grant(Source source) {
    final listing = source.edition!;
    final script = source.script!;
    return {
      'id': source.id,
      'sha256': script.sha256,
      'size': script.size,
      'sites': script.origins,
      'url': script.url.toString(),
      'listing': listing.format == ExtensionFormat.ireaderJs
          ? {
              'id': listing.id,
              'pkg': listing.packageName,
              'name': listing.name,
              'lang': listing.language,
              'version': listing.version,
              'code': listing.code,
              'nsfw': listing.adult,
              'description': '',
              'file': listing.files.single.pathSegments.single,
              'initFunction': listing.initializer,
            }
          : {
              'id': listing.packageName,
              'name': listing.name,
              'lang': listing.language,
              'url': script.url.toString(),
              'nsfw': listing.adult,
              'version': listing.version,
            },
    };
  }

  @override
  Future<void> save(List<InstalledSource> entries) async {
    final encoded = encodeSources(
      entries.map((e) => e.source).where((s) => s.script == null),
    );
    if (entries.length > 500 ||
        utf8.encode(encoded).length > maxManifestBytes) {
      throw const SourceFailure(
        'Source storage is full. Remove unused sources and retry.',
      );
    }
    final json = jsonEncode({
      'rules': encoded,
      'scripts': [
        for (final e in entries)
          if (e.source.script != null) _grant(e.source),
      ],
      'repositories': {
        for (final e in entries)
          if (e.repository != null) e.source.id: e.repository.toString(),
      },
      'disabled': [
        for (final e in entries)
          if (!e.enabled) e.source.id,
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    if (utf8.encode(json).length > maxManifestBytes * 2) {
      throw const SourceFailure(
        'Source storage is full. Remove unused sources and retry.',
      );
    }
    final ok = entries.isEmpty
        ? await prefs.remove(_key)
        : await prefs.setString(_key, json);
    if (!ok) {
      await prefs.reload();
      throw const SourceFailure('Source changes could not be saved.');
    }
  }
}
