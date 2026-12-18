import 'data/local_community_store.dart';
import 'domain/community_repository.dart';

export 'domain/community_models.dart';
export 'domain/community_repository.dart';

final CommunityRepository communityRepository = LocalCommunityStore();
