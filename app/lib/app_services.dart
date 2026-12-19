import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/community/community_services.dart';
import 'features/community/data/supabase_community_repository.dart';
import 'features/library/data/category_rules_store.dart';
import 'features/library/data/reviews_store.dart';
import 'features/library/reviews_service.dart';
import 'features/platform/data/platform_services_impl.dart';
import 'features/platform/platform_services.dart';
import 'features/storage/data/cloud_sync_store.dart';
import 'features/storage/data/sync_config_store.dart';
import 'features/storage/storage_scope.dart';

/// Typed composition container owning NextReader's cross-feature service graph
/// with explicit cache invalidation and lifecycle teardown (zero third-party
/// DI frameworks required).
final class AppServices {
  AppServices({
    required this.syncConfig,
    required this.cloudSync,
    required this.platformSettings,
    required this.community,
    required this.reviews,
    required this.categoryRules,
  });

  factory AppServices.create({
    SharedPreferences? preferences,
    SyncConfigStore? syncConfig,
    CloudSyncStore? cloudSync,
    PlatformSettingsStore? platformSettings,
    CommunityRepository? community,
    ReviewStore? reviews,
    CategoryRulesStore? categoryRules,
  }) {
    final resolvedSync =
        syncConfig ?? SharedPreferencesSyncConfigStore(preferences);
    return AppServices(
      syncConfig: resolvedSync,
      cloudSync: cloudSync ?? SharedPreferencesCloudSyncStore(),
      platformSettings:
          platformSettings ?? SharedPreferencesPlatformSettingsStore(),
      community:
          community ??
          SupabaseCommunityRepository(syncConfigStore: resolvedSync),
      reviews: reviews ?? SharedPreferencesReviewsStore(preferences),
      categoryRules:
          categoryRules ?? SharedPreferencesCategoryRulesStore(preferences),
    );
  }

  final SyncConfigStore syncConfig;
  final CloudSyncStore cloudSync;
  final PlatformSettingsStore platformSettings;
  final CommunityRepository community;
  final ReviewStore reviews;
  final CategoryRulesStore categoryRules;

  /// Invalidates cached Supabase sessions/profiles whenever project URLs or
  /// anon keys change at runtime (parity with IReader's invalidateClients).
  void invalidateSupabaseCaches() {
    community.invalidateCache();
  }

  void dispose() {
    community.invalidateCache();
  }
}

/// Provides [AppServices] down the widget tree via an [InheritedWidget].
class AppServicesScope extends InheritedWidget {
  const AppServicesScope({
    super.key,
    required this.services,
    required super.child,
  });

  final AppServices services;

  static AppServices? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppServicesScope>()?.services;

  @override
  bool updateShouldNotify(AppServicesScope oldWidget) =>
      !identical(services, oldWidget.services);
}
