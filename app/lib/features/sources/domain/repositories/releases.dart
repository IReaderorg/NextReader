import 'dart:typed_data';

typedef PackagePreference = ({String id, String? channel, String updates});

typedef RepositoryPolicy = ({
  String revision,
  String channel,
  String? publicKey,
  String? mirrorUrl,
  List<PackagePreference> packages,
});

typedef RepositoryReview = ({
  String channel,
  bool signed,
  bool unchanged,
  String? sequence,
});

/// One host-selected dependency. The opaque token belongs to this review
/// only. Reusing an installed package never grants it additional access.
typedef RepositoryMember = ({
  String token,
  String id,
  String name,
  String lang,
  String channel,
  String sha256,
  String action,
  int version,
  int abi,
  int minVersion,
  int? maxVersion,
  int? installedVersion,
  int? size,
  bool nsfw,
  List<String> origins,
  List<String> coverOrigins,
  List<String> requiredBy,
});

/// The opaque receipt binds installation and optional screenshots to one
/// reviewed release. Manifest URLs are never used as download instructions.
typedef RepositoryRelease = ({
  Uri repository,
  String receipt,
  bool signed,
  String channel,
  int? size,
  String maintenance,
  String changelog,
  List<String> replacements,
  List<String> dependencies,
  List<String> screenshots,
  bool previous,
  bool held,
  bool compatible,
});

abstract interface class RepositoryPolicyStore {
  Future<RepositoryPolicy> repositoryPolicy(Uri url);
  Future<void> configureRepository(
    Uri url,
    RepositoryPolicy policy, {
    required bool Function() approved,
  });
  Future<void> forgetRepository(Uri url);
  Future<Uint8List> repositoryScreenshot(
    RepositoryRelease release,
    int index, {
    required bool Function() approved,
  });
}
