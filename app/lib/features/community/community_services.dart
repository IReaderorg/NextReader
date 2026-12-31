import 'dart:async';

import '../statistics/domain/statistics_sync_signal.dart'
    show notifyStatisticsSynced;
import '../storage/storage_scope.dart';
import 'data/engine_community_repository.dart';
import 'domain/community_repository.dart';

export 'data/discord_message.dart' show prepareDiscordMessage;
export 'domain/community_models.dart';
export 'domain/community_repository.dart';

final CommunityRepository communityRepository = EngineCommunityRepository(
  settings: syncConfigStore,
  onStatsSynced: notifyStatisticsSynced,
);

void triggerSilentReadingStatsSync({bool force = false}) {
  final repo = communityRepository;
  if (repo is EngineCommunityRepository) {
    unawaited(repo.syncReadingStatsSilently(force: force));
  }
}
