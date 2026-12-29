import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/community/community_services.dart';
import 'features/community/data/engine_community_repository.dart';
import 'features/library/data/category_rules_store.dart';
import 'features/library/data/reviews_store.dart';
import 'features/library/domain/category_rules.dart';
import 'features/library/reviews_service.dart';
import 'features/platform/data/platform_services_impl.dart';
import 'features/platform/platform_services.dart';
import 'features/plugins/plugin_scope.dart';
import 'features/sources/presentation/book_web_view.dart';
import 'features/storage/data/cloud_sync_store.dart';
import 'features/storage/data/personal_sync_store.dart';
import 'features/storage/domain/personal_sync.dart';
import 'features/storage/data/sync_config_store.dart';
import 'features/storage/storage_scope.dart';

/// Typed composition container owning Omnira's cross-feature service graph
/// with explicit cache invalidation and lifecycle teardown (zero third-party
/// DI frameworks required).
final class AppServices {
  AppServices({
    required this.syncConfig,
    required this.cloudSync,
    this.personalSync,
    this.plugins,
    required this.platformSettings,
    MultiWindowOpener? bookWindows,
    this.openBookWebView,
    this.openBookPreview,
    required this.community,
    required this.reviews,
    required this.categoryRules,
  }) : bookWindows = bookWindows ?? multiWindowOpener;

  factory AppServices.create({
    SharedPreferences? preferences,
    SyncConfigStore? syncConfig,
    CloudSyncStore? cloudSync,
    PersonalSyncStore? personalSync,
    PluginController? plugins,
    PlatformSettingsStore? platformSettings,
    MultiWindowOpener? bookWindows,
    OpenBookWebView? openBookWebView,
    OpenBookWebView? openBookPreview,
    CommunityRepository? community,
    ReviewStore? reviews,
    CategoryRulesStore? categoryRules,
  }) {
    final resolvedSync = syncConfig ?? EngineSyncConfigStore();
    return AppServices(
      syncConfig: resolvedSync,
      plugins: plugins,
      cloudSync: cloudSync ?? EngineCloudSyncStore(),
      personalSync:
          personalSync ??
          (preferences != null && cloudSync == null && syncConfig == null
              ? EnginePersonalSync()
              : null),
      platformSettings:
          platformSettings ??
          SharedPreferencesPlatformSettingsStore(preferences),
      bookWindows: bookWindows,
      openBookWebView: openBookWebView,
      openBookPreview: openBookPreview,
      community: community ?? EngineCommunityRepository(settings: resolvedSync),
      reviews: reviews ?? createReviewStore(),
      categoryRules: categoryRules ?? EngineCategoryRulesStore(),
    );
  }

  final PluginController? plugins;
  final SyncConfigStore syncConfig;
  final CloudSyncStore cloudSync;
  final PersonalSyncStore? personalSync;
  final PlatformSettingsStore platformSettings;
  final MultiWindowOpener bookWindows;

  /// An optional live platform adapter. Otherwise the source host opens the
  /// selected book in its approved, isolated browser.
  final OpenBookWebView? openBookWebView;

  /// A separately requested, fixed public capture for reviewed fetch actions.
  final OpenBookWebView? openBookPreview;
  final CommunityRepository community;
  final ReviewStore reviews;
  final CategoryRulesStore categoryRules;

  /// Invalidates cached Supabase sessions/profiles whenever project URLs or
  /// anon keys change at runtime (parity with IReader's invalidateClients).
  void invalidateSupabaseCaches() {
    community.invalidateCache();
  }

  void dispose() {
    plugins?.dispose();
    personalSync?.dispose();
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

  static MultiWindowOpener bookWindowsOf(BuildContext context) =>
      maybeOf(context)?.bookWindows ?? multiWindowOpener;

  @override
  bool updateShouldNotify(AppServicesScope oldWidget) =>
      !identical(services, oldWidget.services);
}
