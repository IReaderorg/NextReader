part of 'wasm_backend_native.dart';

mixin _RepositoryReleases implements RepositoryPolicyStore {
  Future<String> _dir();
  Never _fail(SourceOperation operation, Object error, StackTrace stack);

  @override
  Future<RepositoryPolicy> repositoryPolicy(Uri url) async {
    try {
      final row = await api.wasmRepositoryPolicy(
        dir: await _dir(),
        url: url.toString(),
      );
      return (
        revision: row.revision,
        channel: row.channel,
        publicKey: row.publicKey,
        mirrorUrl: row.mirrorUrl,
        packages: [
          for (final item in row.packages)
            (id: item.id, channel: item.channel, updates: item.updates),
        ],
      );
    } catch (error, stack) {
      _fail(SourceOperation.repositoryRead, error, stack);
    }
  }

  @override
  Future<void> configureRepository(
    Uri url,
    RepositoryPolicy policy, {
    required bool Function() approved,
  }) async {
    try {
      final dir = await _dir();
      if (!approved()) throw const SourceFailure(SourceIssue.locked);
      await api.wasmRepositoryConfigure(
        dir: dir,
        url: url.toString(),
        policy: wire.RepositoryPolicy(
          revision: policy.revision,
          channel: policy.channel,
          mirrorUrl: policy.mirrorUrl,
          publicKey: policy.publicKey,
          packages: [
            for (final item in policy.packages)
              wire.PackagePreference(
                id: item.id,
                channel: item.channel,
                updates: item.updates,
              ),
          ],
        ),
        approved: true,
      );
    } catch (error, stack) {
      _fail(SourceOperation.repositorySave, error, stack);
    }
  }

  @override
  Future<void> forgetRepository(Uri url) async {
    try {
      final dir = await _dir();
      final registered = await api.wasmListRepositories(dir: dir);
      if (registered.any((item) => Uri.tryParse(item) == url)) {
        await api.wasmRemoveRepository(dir: dir, url: url.toString());
      }
    } catch (error, stack) {
      _fail(SourceOperation.repositorySave, error, stack);
    }
  }

  @override
  Future<Uint8List> repositoryScreenshot(
    RepositoryRelease release,
    int index, {
    required bool Function() approved,
  }) async {
    try {
      final dir = await _dir();
      if (!approved()) throw const SourceFailure(SourceIssue.locked);
      return await api.wasmRepositoryScreenshot(
        dir: dir,
        url: release.repository.toString(),
        release: release.receipt,
        index: index,
        consent: true,
      );
    } catch (error, stack) {
      _fail(SourceOperation.repository, error, stack);
    }
  }
}

WasmRepoIndex _reviewedIndex(Uri url, wire.RepositoryReview review) {
  return WasmRepoIndex(
    repoVersion: 1,
    name: review.name,
    indexCount: review.indexCount,
    partial: review.partial,
    review: (
      channel: review.channel,
      signed: review.signed,
      unchanged: review.unchanged,
      sequence: review.sequence?.toString(),
    ),
    sources: [
      for (final row in review.releases)
        WasmRepoEntry(
          id: row.id,
          name: row.name,
          cachedOnly: row.cachedOnly,
          childIndexUrl: row.childIndexUrl,
          language: row.lang,
          supportedTypes: List.unmodifiable(row.supportedTypes ?? const []),
          extractorOnly: row.extractorOnly ?? false,
          version: row.version,
          abi: row.abi,
          adult: row.nsfw,
          origins: List.unmodifiable(row.origins),
          coverOrigins: List.unmodifiable(row.coverOrigins),
          // The module location stays inside the engine.
          wasmUrl: '',
          sha256: row.sha256,
          iconUrl: row.iconUrl,
          description: row.description,
          dependencyPlan: List<RepositoryMember>.unmodifiable([
            for (final member in row.dependencyPlan)
              (
                token: member.token,
                id: member.id,
                name: member.name,
                lang: member.lang,
                channel: member.channel,
                sha256: member.sha256,
                action: member.action,
                version: member.version,
                abi: member.abi,
                minVersion: member.minVersion,
                maxVersion: member.maxVersion,
                installedVersion: member.installedVersion,
                size: member.size,
                nsfw: member.nsfw,
                origins: List<String>.unmodifiable(member.origins),
                coverOrigins: List<String>.unmodifiable(member.coverOrigins),
                requiredBy: List<String>.unmodifiable(member.requiredBy),
              ),
          ]),
          release: (
            repository: url,
            receipt: row.release,
            signed: review.signed,
            channel: row.channel,
            size: row.size,
            maintenance: row.maintenance,
            changelog: row.changelog,
            replacements: List<String>.unmodifiable(row.replacements),
            dependencies: List<String>.unmodifiable(row.dependencies),
            screenshots: List<String>.unmodifiable(row.screenshots),
            previous: row.previous,
            held: row.held,
            compatible: row.compatible,
          ),
        ),
    ],
  );
}
