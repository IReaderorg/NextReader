// Pure-Dart domain models for NextReader's Community Hub, Cloud Profiles,
// Leaderboards, Stories, Character Art Gallery, Feature Store, Spirit Stones,
// Donations, Developer Portal, and Admin/Moderation Tools.
//
// Zero hardcoded novel sources or remote backend credentials exist here.

enum CommunityRole {
  reader,
  translator,
  developer,
  moderator,
  admin;

  String get label => switch (this) {
    CommunityRole.reader => 'Reader',
    CommunityRole.translator => 'Translator',
    CommunityRole.developer => 'Developer',
    CommunityRole.moderator => 'Moderator',
    CommunityRole.admin => 'Admin',
  };

  bool get canAccessDeveloperPortal =>
      this == CommunityRole.developer || this == CommunityRole.admin;

  bool get canModerateContent =>
      this == CommunityRole.moderator || this == CommunityRole.admin;

  bool get canManageRoles => this == CommunityRole.admin;

  static CommunityRole parse(Object? raw) {
    if (raw is String) {
      for (final role in CommunityRole.values) {
        if (role.name == raw) return role;
      }
    }
    return CommunityRole.reader;
  }
}

enum ModerationStatus {
  pending,
  approved,
  rejected;

  String get label => switch (this) {
    ModerationStatus.pending => 'Pending review',
    ModerationStatus.approved => 'Approved',
    ModerationStatus.rejected => 'Rejected',
  };

  static ModerationStatus parse(Object? raw) {
    if (raw is String) {
      for (final status in ModerationStatus.values) {
        if (status.name == raw) return status;
      }
    }
    return ModerationStatus.pending;
  }
}

enum LeaderboardWindow {
  weekly,
  monthly,
  allTime;

  String get label => switch (this) {
    LeaderboardWindow.weekly => 'Weekly',
    LeaderboardWindow.monthly => 'Monthly',
    LeaderboardWindow.allTime => 'All-Time',
  };
}

enum FeatureCategory {
  themes,
  readerTools,
  audioPacks,
  supporterPerks;

  String get label => switch (this) {
    FeatureCategory.themes => 'Themes',
    FeatureCategory.readerTools => 'Reader Tools',
    FeatureCategory.audioPacks => 'Audio Packs',
    FeatureCategory.supporterPerks => 'Supporter Perks',
  };

  static FeatureCategory parse(Object? raw) {
    if (raw is String) {
      for (final cat in FeatureCategory.values) {
        if (cat.name == raw) return cat;
      }
    }
    return FeatureCategory.readerTools;
  }
}

final class CloudProfile {
  const CloudProfile({
    required this.id,
    required this.handle,
    required this.displayName,
    this.bio = '',
    this.role = CommunityRole.reader,
    this.signedIn = false,
    this.supporterTier = '',
    this.avatarSeed = 0,
    this.entitlements = const <String>{},
    this.lastCheckInDay = 0,
  });

  final String id;
  final String handle;
  final String displayName;
  final String bio;
  final CommunityRole role;
  final bool signedIn;
  final String supporterTier;
  final int avatarSeed;
  final Set<String> entitlements;
  final int lastCheckInDay;

  bool hasEntitlement(String featureId) => entitlements.contains(featureId);

  CloudProfile copyWith({
    String? id,
    String? handle,
    String? displayName,
    String? bio,
    CommunityRole? role,
    bool? signedIn,
    String? supporterTier,
    int? avatarSeed,
    Set<String>? entitlements,
    int? lastCheckInDay,
  }) => CloudProfile(
    id: id ?? this.id,
    handle: handle ?? this.handle,
    displayName: displayName ?? this.displayName,
    bio: bio ?? this.bio,
    role: role ?? this.role,
    signedIn: signedIn ?? this.signedIn,
    supporterTier: supporterTier ?? this.supporterTier,
    avatarSeed: avatarSeed ?? this.avatarSeed,
    entitlements: entitlements ?? this.entitlements,
    lastCheckInDay: lastCheckInDay ?? this.lastCheckInDay,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'handle': handle,
    'displayName': displayName,
    'bio': bio,
    'role': role.name,
    'signedIn': signedIn,
    'supporterTier': supporterTier,
    'avatarSeed': avatarSeed,
    'entitlements': entitlements.toList()..sort(),
    'lastCheckInDay': lastCheckInDay,
  };

  static CloudProfile fromJson(Object? raw) {
    if (raw is! Map) {
      return const CloudProfile(
        id: 'local-reader',
        handle: '@reader',
        displayName: 'Local Reader',
      );
    }
    final rawEntitlements = raw['entitlements'];
    final entitlements = <String>{
      if (rawEntitlements is List)
        for (final item in rawEntitlements)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    };
    return CloudProfile(
      id: raw['id'] is String && (raw['id'] as String).isNotEmpty
          ? raw['id'] as String
          : 'local-reader',
      handle: raw['handle'] is String && (raw['handle'] as String).isNotEmpty
          ? raw['handle'] as String
          : '@reader',
      displayName:
          raw['displayName'] is String &&
              (raw['displayName'] as String).isNotEmpty
          ? raw['displayName'] as String
          : 'Local Reader',
      bio: raw['bio'] is String ? raw['bio'] as String : '',
      role: CommunityRole.parse(raw['role']),
      signedIn: raw['signedIn'] == true,
      supporterTier: raw['supporterTier'] is String
          ? raw['supporterTier'] as String
          : '',
      avatarSeed: raw['avatarSeed'] is int ? raw['avatarSeed'] as int : 0,
      entitlements: entitlements,
      lastCheckInDay: raw['lastCheckInDay'] is int
          ? raw['lastCheckInDay'] as int
          : 0,
    );
  }
}

final class LeaderboardEntry {
  const LeaderboardEntry({
    required this.profileId,
    required this.displayName,
    required this.handle,
    required this.role,
    required this.readingMinutes,
    required this.chaptersRead,
    required this.streakDays,
    required this.xp,
    this.isCurrentUser = false,
  });

  final String profileId;
  final String displayName;
  final String handle;
  final CommunityRole role;
  final int readingMinutes;
  final int chaptersRead;
  final int streakDays;
  final int xp;
  final bool isCurrentUser;
}

final class CommunityStory {
  const CommunityStory({
    required this.id,
    required this.title,
    required this.authorName,
    required this.authorHandle,
    required this.genre,
    required this.synopsis,
    required this.body,
    required this.createdAtMs,
    this.likes = 0,
    this.likedByMe = false,
    this.status = ModerationStatus.approved,
    this.moderationNote = '',
  });

  final String id;
  final String title;
  final String authorName;
  final String authorHandle;
  final String genre;
  final String synopsis;
  final String body;
  final int createdAtMs;
  final int likes;
  final bool likedByMe;
  final ModerationStatus status;
  final String moderationNote;

  CommunityStory copyWith({
    String? title,
    String? genre,
    String? synopsis,
    String? body,
    int? likes,
    bool? likedByMe,
    ModerationStatus? status,
    String? moderationNote,
  }) => CommunityStory(
    id: id,
    title: title ?? this.title,
    authorName: authorName,
    authorHandle: authorHandle,
    genre: genre ?? this.genre,
    synopsis: synopsis ?? this.synopsis,
    body: body ?? this.body,
    createdAtMs: createdAtMs,
    likes: likes ?? this.likes,
    likedByMe: likedByMe ?? this.likedByMe,
    status: status ?? this.status,
    moderationNote: moderationNote ?? this.moderationNote,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'authorName': authorName,
    'authorHandle': authorHandle,
    'genre': genre,
    'synopsis': synopsis,
    'body': body,
    'createdAtMs': createdAtMs,
    'likes': likes,
    'likedByMe': likedByMe,
    'status': status.name,
    'moderationNote': moderationNote,
  };

  static CommunityStory? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || title is! String || id.isEmpty || title.isEmpty) {
      return null;
    }
    return CommunityStory(
      id: id,
      title: title,
      authorName: raw['authorName'] is String
          ? raw['authorName'] as String
          : 'Reader',
      authorHandle: raw['authorHandle'] is String
          ? raw['authorHandle'] as String
          : '@reader',
      genre: raw['genre'] is String ? raw['genre'] as String : 'Fantasy',
      synopsis: raw['synopsis'] is String ? raw['synopsis'] as String : '',
      body: raw['body'] is String ? raw['body'] as String : '',
      createdAtMs: raw['createdAtMs'] is int ? raw['createdAtMs'] as int : 0,
      likes: raw['likes'] is int ? raw['likes'] as int : 0,
      likedByMe: raw['likedByMe'] == true,
      status: ModerationStatus.parse(raw['status']),
      moderationNote: raw['moderationNote'] is String
          ? raw['moderationNote'] as String
          : '',
    );
  }
}

final class CharacterArtItem {
  const CharacterArtItem({
    required this.id,
    required this.characterName,
    required this.novelTitle,
    required this.artistName,
    required this.artistHandle,
    required this.styleTag,
    required this.caption,
    required this.accentHex,
    required this.createdAtMs,
    this.imageUrl = '',
    this.likes = 0,
    this.likedByMe = false,
    this.status = ModerationStatus.approved,
    this.moderationNote = '',
  });

  final String id;
  final String characterName;
  final String novelTitle;
  final String artistName;
  final String artistHandle;
  final String styleTag;
  final String caption;
  final int accentHex;
  final int createdAtMs;
  final String imageUrl;
  final int likes;
  final bool likedByMe;
  final ModerationStatus status;
  final String moderationNote;

  CharacterArtItem copyWith({
    int? likes,
    bool? likedByMe,
    ModerationStatus? status,
    String? moderationNote,
  }) => CharacterArtItem(
    id: id,
    characterName: characterName,
    novelTitle: novelTitle,
    artistName: artistName,
    artistHandle: artistHandle,
    styleTag: styleTag,
    caption: caption,
    accentHex: accentHex,
    createdAtMs: createdAtMs,
    imageUrl: imageUrl,
    likes: likes ?? this.likes,
    likedByMe: likedByMe ?? this.likedByMe,
    status: status ?? this.status,
    moderationNote: moderationNote ?? this.moderationNote,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'characterName': characterName,
    'novelTitle': novelTitle,
    'artistName': artistName,
    'artistHandle': artistHandle,
    'styleTag': styleTag,
    'caption': caption,
    'accentHex': accentHex,
    'createdAtMs': createdAtMs,
    'imageUrl': imageUrl,
    'likes': likes,
    'likedByMe': likedByMe,
    'status': status.name,
    'moderationNote': moderationNote,
  };

  static CharacterArtItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final characterName = raw['characterName'];
    if (id is! String ||
        characterName is! String ||
        id.isEmpty ||
        characterName.isEmpty) {
      return null;
    }
    return CharacterArtItem(
      id: id,
      characterName: characterName,
      novelTitle: raw['novelTitle'] is String
          ? raw['novelTitle'] as String
          : 'Original',
      artistName: raw['artistName'] is String
          ? raw['artistName'] as String
          : 'Artist',
      artistHandle: raw['artistHandle'] is String
          ? raw['artistHandle'] as String
          : '@artist',
      styleTag: raw['styleTag'] is String
          ? raw['styleTag'] as String
          : 'Illustration',
      caption: raw['caption'] is String ? raw['caption'] as String : '',
      accentHex: raw['accentHex'] is int ? raw['accentHex'] as int : 0xFF28559A,
      createdAtMs: raw['createdAtMs'] is int ? raw['createdAtMs'] as int : 0,
      imageUrl: raw['imageUrl'] is String ? raw['imageUrl'] as String : '',
      likes: raw['likes'] is int ? raw['likes'] as int : 0,
      likedByMe: raw['likedByMe'] == true,
      status: ModerationStatus.parse(raw['status']),
      moderationNote: raw['moderationNote'] is String
          ? raw['moderationNote'] as String
          : '',
    );
  }
}

final class FeatureStoreItem {
  const FeatureStoreItem({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    required this.costStones,
    required this.version,
    this.requiresRole,
  });

  final String id;
  final String name;
  final String description;
  final FeatureCategory category;
  final int costStones;
  final String version;
  final CommunityRole? requiresRole;

  bool get isFree => costStones <= 0;
}

final class SpiritStoneTransaction {
  const SpiritStoneTransaction({
    required this.id,
    required this.delta,
    required this.reason,
    required this.timestampMs,
  });

  final String id;
  final int delta;
  final String reason;
  final int timestampMs;

  Map<String, Object?> toJson() => {
    'id': id,
    'delta': delta,
    'reason': reason,
    'timestampMs': timestampMs,
  };

  static SpiritStoneTransaction? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final delta = raw['delta'];
    final reason = raw['reason'];
    if (id is! String || delta is! int || reason is! String) return null;
    return SpiritStoneTransaction(
      id: id,
      delta: delta,
      reason: reason,
      timestampMs: raw['timestampMs'] is int ? raw['timestampMs'] as int : 0,
    );
  }
}

final class DeveloperSubmission {
  const DeveloperSubmission({
    required this.id,
    required this.packageId,
    required this.name,
    required this.version,
    required this.abiVersion,
    required this.sha256,
    required this.authorHandle,
    required this.notes,
    required this.createdAtMs,
    this.status = ModerationStatus.pending,
    this.moderationNote = '',
  });

  final String id;
  final String packageId;
  final String name;
  final String version;
  final int abiVersion;
  final String sha256;
  final String authorHandle;
  final String notes;
  final int createdAtMs;
  final ModerationStatus status;
  final String moderationNote;

  DeveloperSubmission copyWith({
    ModerationStatus? status,
    String? moderationNote,
  }) => DeveloperSubmission(
    id: id,
    packageId: packageId,
    name: name,
    version: version,
    abiVersion: abiVersion,
    sha256: sha256,
    authorHandle: authorHandle,
    notes: notes,
    createdAtMs: createdAtMs,
    status: status ?? this.status,
    moderationNote: moderationNote ?? this.moderationNote,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'packageId': packageId,
    'name': name,
    'version': version,
    'abiVersion': abiVersion,
    'sha256': sha256,
    'authorHandle': authorHandle,
    'notes': notes,
    'createdAtMs': createdAtMs,
    'status': status.name,
    'moderationNote': moderationNote,
  };

  static DeveloperSubmission? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final packageId = raw['packageId'];
    final name = raw['name'];
    if (id is! String || packageId is! String || name is! String) return null;
    return DeveloperSubmission(
      id: id,
      packageId: packageId,
      name: name,
      version: raw['version'] is String ? raw['version'] as String : '1.0.0',
      abiVersion: raw['abiVersion'] is int ? raw['abiVersion'] as int : 1,
      sha256: raw['sha256'] is String ? raw['sha256'] as String : '',
      authorHandle: raw['authorHandle'] is String
          ? raw['authorHandle'] as String
          : '@dev',
      notes: raw['notes'] is String ? raw['notes'] as String : '',
      createdAtMs: raw['createdAtMs'] is int ? raw['createdAtMs'] as int : 0,
      status: ModerationStatus.parse(raw['status']),
      moderationNote: raw['moderationNote'] is String
          ? raw['moderationNote'] as String
          : '',
    );
  }
}

final class ModerationAuditEntry {
  const ModerationAuditEntry({
    required this.id,
    required this.actorHandle,
    required this.actorRole,
    required this.action,
    required this.targetLabel,
    required this.timestampMs,
  });

  final String id;
  final String actorHandle;
  final CommunityRole actorRole;
  final String action;
  final String targetLabel;
  final int timestampMs;

  Map<String, Object?> toJson() => {
    'id': id,
    'actorHandle': actorHandle,
    'actorRole': actorRole.name,
    'action': action,
    'targetLabel': targetLabel,
    'timestampMs': timestampMs,
  };

  static ModerationAuditEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final action = raw['action'];
    final targetLabel = raw['targetLabel'];
    if (id is! String || action is! String || targetLabel is! String) {
      return null;
    }
    return ModerationAuditEntry(
      id: id,
      actorHandle: raw['actorHandle'] is String
          ? raw['actorHandle'] as String
          : '@mod',
      actorRole: CommunityRole.parse(raw['actorRole']),
      action: action,
      targetLabel: targetLabel,
      timestampMs: raw['timestampMs'] is int ? raw['timestampMs'] as int : 0,
    );
  }
}

final class CommunityState {
  const CommunityState({
    required this.profile,
    required this.spiritStones,
    required this.transactions,
    required this.stories,
    required this.artItems,
    required this.submissions,
    required this.auditLog,
    this.totalDonatedStones = 0,
  });

  final CloudProfile profile;
  final int spiritStones;
  final List<SpiritStoneTransaction> transactions;
  final List<CommunityStory> stories;
  final List<CharacterArtItem> artItems;
  final List<DeveloperSubmission> submissions;
  final List<ModerationAuditEntry> auditLog;
  final int totalDonatedStones;

  int get pendingModerationCount =>
      stories.where((s) => s.status == ModerationStatus.pending).length +
      artItems.where((a) => a.status == ModerationStatus.pending).length +
      submissions.where((d) => d.status == ModerationStatus.pending).length;

  CommunityState copyWith({
    CloudProfile? profile,
    int? spiritStones,
    List<SpiritStoneTransaction>? transactions,
    List<CommunityStory>? stories,
    List<CharacterArtItem>? artItems,
    List<DeveloperSubmission>? submissions,
    List<ModerationAuditEntry>? auditLog,
    int? totalDonatedStones,
  }) => CommunityState(
    profile: profile ?? this.profile,
    spiritStones: spiritStones ?? this.spiritStones,
    transactions: transactions ?? this.transactions,
    stories: stories ?? this.stories,
    artItems: artItems ?? this.artItems,
    submissions: submissions ?? this.submissions,
    auditLog: auditLog ?? this.auditLog,
    totalDonatedStones: totalDonatedStones ?? this.totalDonatedStones,
  );
}
