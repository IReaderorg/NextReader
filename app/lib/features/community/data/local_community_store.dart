import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/community_models.dart';
import '../domain/community_repository.dart';

/// SharedPreferences-backed persistent [CommunityRepository] implementing
/// Cloud Profiles, Community Stories, Character Art Gallery, Feature Store
/// entitlements, Spirit Stones ledger & Donations, Developer Portal, and
/// Admin/Moderation workflows with strict role enforcement.
final class LocalCommunityStore implements CommunityRepository {
  LocalCommunityStore({int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const _storageKey = 'community.ecosystem.v1';
  static const int _initialSpiritStones = 200;
  static const int _dailyCheckInReward = 25;

  final int Function() _nowMs;
  CommunityState? _cached;

  CommunityState _defaultState() {
    final now = _nowMs();
    return CommunityState(
      profile: const CloudProfile(
        id: 'local-reader',
        handle: '@reader',
        displayName: 'Local Reader',
        bio: 'Exploring novels offline and across external WASM sources.',
        role: CommunityRole.reader,
        signedIn: false,
        entitlements: {'pack.serif_typography'},
      ),
      spiritStones: _initialSpiritStones,
      transactions: [
        SpiritStoneTransaction(
          id: 'tx-welcome',
          delta: _initialSpiritStones,
          reason: 'Welcome Spirit Stones grant',
          timestampMs: now,
        ),
      ],
      stories: [
        CommunityStory(
          id: 'story-lantern-harbor',
          title: 'The Lantern Keeper’s Ledger',
          authorName: 'Linnea Sol',
          authorHandle: '@linnea',
          genre: 'Fantasy',
          synopsis: 'Every midnight, the harbor lamps record a single forgotten line from a traveler’s book.',
          body:
              'Fog rolled over the basalt pier as the seventh lantern hissed awake.\n\n'
              'Mira opened her brass-bound ledger and copied the shimmer of words drifting across the glass. '
              'Tonight’s entry belonged to a voyager who had crossed three seas searching for a chapter no library dared keep.\n\n'
              '“Ink remembers what tide erases,” she whispered, sealing the page before dawn broke.',
          createdAtMs: now - 86400000 * 2,
          likes: 18,
          status: ModerationStatus.approved,
        ),
        CommunityStory(
          id: 'story-clockwork-library',
          title: 'Clockwork Annex',
          authorName: 'Kaito Ren',
          authorHandle: '@kaito_dev',
          genre: 'Sci-Fi',
          synopsis: 'A quiet archivist discovers a mezzanine where chapters rearrange themselves after midnight.',
          body:
              'The brass index cards clicked softly inside Drawer Forty-Two.\n\n'
              'Whenever the rain struck the observatory dome, the footnotes swapped places with the epilogues, '
              'revealing maps to cities that had not yet been written.',
          createdAtMs: now - 86400000,
          likes: 11,
          status: ModerationStatus.approved,
        ),
      ],
      artItems: [
        CharacterArtItem(
          id: 'art-aria-harbor',
          characterName: 'Aria of the Silver Pier',
          novelTitle: 'The Lantern Keeper’s Ledger',
          artistName: 'Sora Vale',
          artistHandle: '@soravale',
          styleTag: 'Painterly',
          caption: 'Cloak pinned with a brass compass under harbor fog.',
          accentHex: 0xFF1F4E79,
          createdAtMs: now - 86400000 * 2,
          likes: 24,
          status: ModerationStatus.approved,
        ),
        CharacterArtItem(
          id: 'art-chronicle-knight',
          characterName: 'Vaelen the Archivist',
          novelTitle: 'Clockwork Annex',
          artistName: 'Mina Ash',
          artistHandle: '@mina_reads',
          styleTag: 'Ink & Gold',
          caption:
              'Holding a glowing astrolabe amid floating manuscript pages.',
          accentHex: 0xFF6B4C1E,
          createdAtMs: now - 86400000,
          likes: 15,
          status: ModerationStatus.approved,
        ),
      ],
      submissions: const [],
      auditLog: const [],
      totalDonatedStones: 0,
    );
  }

  String _nextId(String prefix) => '$prefix-${_nowMs()}';

  Future<CommunityState> _persist(CommunityState next) async {
    _cached = next;
    final prefs = await SharedPreferences.getInstance();
    final payload = jsonEncode({
      'profile': next.profile.toJson(),
      'spiritStones': next.spiritStones,
      'totalDonatedStones': next.totalDonatedStones,
      'transactions': [for (final t in next.transactions) t.toJson()],
      'stories': [for (final s in next.stories) s.toJson()],
      'artItems': [for (final a in next.artItems) a.toJson()],
      'submissions': [for (final d in next.submissions) d.toJson()],
      'auditLog': [for (final e in next.auditLog) e.toJson()],
    });
    await prefs.setString(_storageKey, payload);
    return next;
  }

  @override
  Future<CommunityState> load() async {
    if (_cached != null) return _cached!;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return _persist(_defaultState());
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return await _persist(_defaultState());
      final fallback = _defaultState();
      final profile = CloudProfile.fromJson(decoded['profile']);
      final stones = decoded['spiritStones'] is int
          ? (decoded['spiritStones'] as int).clamp(0, 10000000)
          : fallback.spiritStones;
      final donated = decoded['totalDonatedStones'] is int
          ? (decoded['totalDonatedStones'] as int).clamp(0, 10000000)
          : 0;
      List<T> parseList<T>(Object? field, T? Function(Object?) parser) {
        if (field is! List) return const [];
        return [for (final item in field) ?parser(item)];
      }

      final state = CommunityState(
        profile: profile,
        spiritStones: stones,
        totalDonatedStones: donated,
        transactions: parseList(
          decoded['transactions'],
          SpiritStoneTransaction.fromJson,
        ),
        stories: parseList(decoded['stories'], CommunityStory.fromJson),
        artItems: parseList(decoded['artItems'], CharacterArtItem.fromJson),
        submissions: parseList(
          decoded['submissions'],
          DeveloperSubmission.fromJson,
        ),
        auditLog: parseList(decoded['auditLog'], ModerationAuditEntry.fromJson),
      );
      _cached = state;
      return state;
    } catch (_) {
      return _persist(_defaultState());
    }
  }

  @override
  Future<CommunityState> updateProfile({
    String? displayName,
    String? handle,
    String? bio,
    bool? signedIn,
    int? avatarSeed,
  }) async {
    final current = await load();
    final cleanName = displayName?.trim();
    if (cleanName != null && cleanName.isEmpty) {
      throw const FormatException('Display name cannot be empty.');
    }
    var cleanHandle = handle?.trim();
    if (cleanHandle != null) {
      if (cleanHandle.isEmpty) {
        throw const FormatException('Handle cannot be empty.');
      }
      if (!cleanHandle.startsWith('@')) cleanHandle = '@$cleanHandle';
    }
    final nextProfile = current.profile.copyWith(
      displayName: cleanName ?? current.profile.displayName,
      handle: cleanHandle ?? current.profile.handle,
      bio: bio?.trim() ?? current.profile.bio,
      signedIn: signedIn ?? current.profile.signedIn,
      avatarSeed: avatarSeed ?? current.profile.avatarSeed,
    );
    return _persist(current.copyWith(profile: nextProfile));
  }

  @override
  Future<CommunityState> setRole(
    CommunityRole role, {
    bool adminOverride = false,
  }) async {
    final current = await load();
    if (!adminOverride) {
      CommunityAccessControl.requireAdmin(current.profile);
    }
    final entry = ModerationAuditEntry(
      id: _nextId('audit'),
      actorHandle: current.profile.handle,
      actorRole: current.profile.role,
      action: 'Role changed to ${role.label}',
      targetLabel: current.profile.handle,
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        profile: current.profile.copyWith(role: role),
        auditLog: [entry, ...current.auditLog].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> claimDailyCheckIn(int todayDayNumber) async {
    final current = await load();
    if (current.profile.lastCheckInDay >= todayDayNumber) {
      throw const CommunityAccessException(
        'Today’s Spirit Stones check-in has already been claimed.',
      );
    }
    final tx = SpiritStoneTransaction(
      id: _nextId('tx-checkin'),
      delta: _dailyCheckInReward,
      reason: 'Daily Community Hub check-in',
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        profile: current.profile.copyWith(lastCheckInDay: todayDayNumber),
        spiritStones: current.spiritStones + _dailyCheckInReward,
        transactions: [tx, ...current.transactions].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> unlockFeature(FeatureStoreItem item) async {
    final current = await load();
    CommunityAccessControl.verifyUnlockEligibility(
      profile: current.profile,
      item: item,
      balance: current.spiritStones,
    );
    final nextEntitlements = {...current.profile.entitlements, item.id};
    final nextTransactions = [
      if (item.costStones > 0)
        SpiritStoneTransaction(
          id: _nextId('tx-store'),
          delta: -item.costStones,
          reason: 'Unlocked ${item.name}',
          timestampMs: _nowMs(),
        ),
      ...current.transactions,
    ].take(50).toList();
    return _persist(
      current.copyWith(
        profile: current.profile.copyWith(entitlements: nextEntitlements),
        spiritStones: current.spiritStones - item.costStones,
        transactions: nextTransactions,
      ),
    );
  }

  @override
  Future<CommunityState> donateSpiritStones({
    required String tierId,
    required String badgeTitle,
    required int stones,
  }) async {
    final current = await load();
    if (stones <= 0) {
      throw const FormatException('Donation amount must be positive.');
    }
    if (current.spiritStones < stones) {
      throw CommunityAccessException(
        'Need $stones Spirit Stones to pledge this supporter tier (balance: ${current.spiritStones}).',
      );
    }
    final tx = SpiritStoneTransaction(
      id: _nextId('tx-donate'),
      delta: -stones,
      reason: 'Supporter pledge · $badgeTitle',
      timestampMs: _nowMs(),
    );
    final nextEntitlements = {...current.profile.entitlements, tierId};
    return _persist(
      current.copyWith(
        profile: current.profile.copyWith(
          supporterTier: badgeTitle,
          entitlements: nextEntitlements,
        ),
        spiritStones: current.spiritStones - stones,
        totalDonatedStones: current.totalDonatedStones + stones,
        transactions: [tx, ...current.transactions].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> publishStory({
    required String title,
    required String genre,
    required String synopsis,
    required String body,
  }) async {
    final current = await load();
    if (title.trim().length < 2 || body.trim().length < 10) {
      throw const FormatException(
        'Enter a story title and at least 10 characters of story text.',
      );
    }
    final autoApproved = current.profile.role.canModerateContent;
    final story = CommunityStory(
      id: _nextId('story'),
      title: title.trim(),
      authorName: current.profile.displayName,
      authorHandle: current.profile.handle,
      genre: genre.trim().isEmpty ? 'Fantasy' : genre.trim(),
      synopsis: synopsis.trim(),
      body: body.trim(),
      createdAtMs: _nowMs(),
      status: autoApproved
          ? ModerationStatus.approved
          : ModerationStatus.pending,
    );
    return _persist(current.copyWith(stories: [story, ...current.stories]));
  }

  @override
  Future<CommunityState> toggleStoryLike(String storyId) async {
    final current = await load();
    final updated = [
      for (final story in current.stories)
        if (story.id == storyId)
          story.copyWith(
            likedByMe: !story.likedByMe,
            likes: story.likedByMe
                ? (story.likes - 1).clamp(0, 999999)
                : story.likes + 1,
          )
        else
          story,
    ];
    return _persist(current.copyWith(stories: updated));
  }

  @override
  Future<CommunityState> submitCharacterArt({
    required String characterName,
    required String novelTitle,
    required String styleTag,
    required String caption,
    required int accentHex,
    String imageUrl = '',
  }) async {
    final current = await load();
    if (characterName.trim().length < 2 || novelTitle.trim().length < 2) {
      throw const FormatException(
        'Enter both a character name and novel title.',
      );
    }
    final urlError = CommunityAccessControl.validateArtUrl(imageUrl);
    if (urlError != null) throw FormatException(urlError);
    final autoApproved = current.profile.role.canModerateContent;
    final art = CharacterArtItem(
      id: _nextId('art'),
      characterName: characterName.trim(),
      novelTitle: novelTitle.trim(),
      artistName: current.profile.displayName,
      artistHandle: current.profile.handle,
      styleTag: styleTag.trim().isEmpty ? 'Illustration' : styleTag.trim(),
      caption: caption.trim(),
      accentHex: accentHex,
      imageUrl: imageUrl.trim(),
      createdAtMs: _nowMs(),
      status: autoApproved
          ? ModerationStatus.approved
          : ModerationStatus.pending,
    );
    return _persist(current.copyWith(artItems: [art, ...current.artItems]));
  }

  @override
  Future<CommunityState> toggleArtLike(String artId) async {
    final current = await load();
    final updated = [
      for (final item in current.artItems)
        if (item.id == artId)
          item.copyWith(
            likedByMe: !item.likedByMe,
            likes: item.likedByMe
                ? (item.likes - 1).clamp(0, 999999)
                : item.likes + 1,
          )
        else
          item,
    ];
    return _persist(current.copyWith(artItems: updated));
  }

  @override
  Future<CommunityState> submitDeveloperPackage({
    required String packageId,
    required String name,
    required String version,
    required int abiVersion,
    required String sha256,
    required String notes,
  }) async {
    final current = await load();
    CommunityAccessControl.requireDeveloper(current.profile);
    final error = CommunityAccessControl.validateWasmSubmission(
      packageId: packageId,
      name: name,
      version: version,
      abiVersion: abiVersion,
      sha256: sha256,
    );
    if (error != null) throw FormatException(error);

    final submission = DeveloperSubmission(
      id: _nextId('sub'),
      packageId: packageId.trim(),
      name: name.trim(),
      version: version.trim(),
      abiVersion: abiVersion,
      sha256: sha256.trim().toLowerCase(),
      authorHandle: current.profile.handle,
      notes: notes.trim(),
      createdAtMs: _nowMs(),
      status: ModerationStatus.pending,
    );
    return _persist(
      current.copyWith(submissions: [submission, ...current.submissions]),
    );
  }

  @override
  Future<CommunityState> moderateStory({
    required String storyId,
    required ModerationStatus status,
    String note = '',
  }) async {
    final current = await load();
    CommunityAccessControl.requireModerator(current.profile);
    String label = storyId;
    final updated = [
      for (final story in current.stories)
        if (story.id == storyId)
          () {
            label = story.title;
            return story.copyWith(status: status, moderationNote: note.trim());
          }()
        else
          story,
    ];
    final audit = ModerationAuditEntry(
      id: _nextId('audit'),
      actorHandle: current.profile.handle,
      actorRole: current.profile.role,
      action: 'Story ${status.name}',
      targetLabel: label,
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        stories: updated,
        auditLog: [audit, ...current.auditLog].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> moderateArt({
    required String artId,
    required ModerationStatus status,
    String note = '',
  }) async {
    final current = await load();
    CommunityAccessControl.requireModerator(current.profile);
    String label = artId;
    final updated = [
      for (final art in current.artItems)
        if (art.id == artId)
          () {
            label = art.characterName;
            return art.copyWith(status: status, moderationNote: note.trim());
          }()
        else
          art,
    ];
    final audit = ModerationAuditEntry(
      id: _nextId('audit'),
      actorHandle: current.profile.handle,
      actorRole: current.profile.role,
      action: 'Character art ${status.name}',
      targetLabel: label,
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        artItems: updated,
        auditLog: [audit, ...current.auditLog].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> moderateSubmission({
    required String submissionId,
    required ModerationStatus status,
    String note = '',
  }) async {
    final current = await load();
    CommunityAccessControl.requireModerator(current.profile);
    String label = submissionId;
    final updated = [
      for (final sub in current.submissions)
        if (sub.id == submissionId)
          () {
            label = '${sub.name} v${sub.version}';
            return sub.copyWith(status: status, moderationNote: note.trim());
          }()
        else
          sub,
    ];
    final audit = ModerationAuditEntry(
      id: _nextId('audit'),
      actorHandle: current.profile.handle,
      actorRole: current.profile.role,
      action: 'Package ${status.name}',
      targetLabel: label,
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        submissions: updated,
        auditLog: [audit, ...current.auditLog].take(50).toList(),
      ),
    );
  }

  @override
  Future<CommunityState> adminGrantEntitlement({
    required String featureId,
    required bool grant,
  }) async {
    final current = await load();
    CommunityAccessControl.requireAdmin(current.profile);
    final nextEntitlements = {...current.profile.entitlements};
    if (grant) {
      nextEntitlements.add(featureId);
    } else {
      nextEntitlements.remove(featureId);
    }
    final audit = ModerationAuditEntry(
      id: _nextId('audit'),
      actorHandle: current.profile.handle,
      actorRole: current.profile.role,
      action: grant ? 'Granted entitlement' : 'Revoked entitlement',
      targetLabel: featureId,
      timestampMs: _nowMs(),
    );
    return _persist(
      current.copyWith(
        profile: current.profile.copyWith(entitlements: nextEntitlements),
        auditLog: [audit, ...current.auditLog].take(50).toList(),
      ),
    );
  }
}
