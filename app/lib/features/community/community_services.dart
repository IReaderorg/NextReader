import '../storage/storage_scope.dart';
import 'data/engine_community_repository.dart';
import 'domain/community_repository.dart';

export 'data/discord_message.dart' show prepareDiscordMessage;
export 'domain/community_models.dart';
export 'domain/community_repository.dart';

final CommunityRepository communityRepository = EngineCommunityRepository(
  settings: syncConfigStore,
);

