import '../storage/storage_scope.dart';
import 'data/supabase_community_repository.dart';
import 'domain/community_repository.dart';

export 'domain/community_models.dart';
export 'domain/community_repository.dart';

final CommunityRepository communityRepository = SupabaseCommunityRepository(
  syncConfigStore: syncConfigStore,
);
