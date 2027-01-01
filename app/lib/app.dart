import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_licenses.dart';
import 'platform/display.dart';
import 'app_services.dart';
import 'features/library/domain/opds.dart';
import 'features/library/presentation/opds_catalog.dart';
import 'features/library/presentation/book_import_dialog.dart';
import 'features/library/presentation/default_category.dart';
import 'features/community/community_services.dart'
    show triggerSilentReadingStatsSync;
import 'features/community/presentation/community_hub_page.dart';
import 'features/downloads/domain/downloads.dart'
    show DownloadAction, DownloadException, DownloadQueue, DownloadState;
import 'features/downloads/domain/linked_library.dart';
import 'features/downloads/domain/source_library.dart';
import 'features/downloads/download_services.dart';
import 'features/downloads/download_actions.dart';
import 'features/platform/platform_services.dart';
import 'features/plugins/plugin_scope.dart';
import 'features/plugins/domain/plugins.dart' show PluginKind;
import 'features/preferences/presentation/preference_pages.dart'
    show showAppearancePreferences, showReaderPreferences;
import 'features/preferences/settings_page.dart';
import 'features/reader/domain/reader_backdrop.dart';
import 'features/reader/presentation/reader_page.dart'
    show openListeningOnActiveReader;
import 'features/speech/domain/speech.dart' show SpeechAction;
import 'features/speech/speech_services.dart'
    show
        listeningPreferences,
        speechRepository,
        speechSequence,
        speechSupported,
        voiceRepository;
import 'features/speech/presentation/audio_studio_page.dart';
import 'features/speech/presentation/speech_sheet.dart'
    show SpeechSheet, isListeningPlayerOpen;
import 'features/translation/presentation/translation_notifications.dart'
    show TranslationNotificationMonitor;
import 'features/translation/translation.dart';
import 'features/video/video_services.dart' show mediaDownloads;
import 'features/video/presentation/video_player_page.dart'
    show VideoPlayerPage;
import 'design/chapter_body.dart';
import 'design/command_palette.dart';
import 'design/controls.dart';
import 'design/motion.dart';
import 'design/theme.dart';
import 'design/navigation.dart';
import 'features/library/presentation/activity_page.dart';
import 'features/library/presentation/book_cover.dart' show BookCoverWindow;
import 'features/more/presentation/more_page.dart';
import 'features/storage/presentation/personal_schedule.dart';
import 'features/more/presentation/local_issue_monitor.dart';
import 'features/more/presentation/info_pages.dart' show AppUpdateNotice;
import 'features/library/domain/library.dart';
import 'features/library/domain/shelf/shelf_view.dart' show ShelfView;
import 'features/onboarding/onboarding_screen.dart';
import 'features/storage/domain/destination.dart';
import 'features/storage/presentation/sync_backup_page.dart';
import 'features/storage/storage_scope.dart';
import 'features/library/presentation/open_library_book.dart';
import 'features/library/presentation/book_lookup.dart';
import 'features/library/presentation/epub_transfer_sheet.dart';
import 'features/library/presentation/shelf.dart';
import 'features/reader/fonts.dart' show ReaderFontRepository;
import 'features/sources/domain/source.dart';
import 'features/sources/source_services.dart' show revokeTemporarySourceAccess;
import 'features/sources/webview_challenge.dart';
import 'features/sources/presentation/browse_page.dart' show BrowsePage;
import 'features/sources/presentation/add_source_page.dart';
import 'features/sources/presentation/available_sources_view.dart';
import 'features/sources/presentation/sources_page.dart';
import 'features/sources/presentation/migrate_linked_book.dart';
import 'features/sources/repositories.dart';
import 'features/statistics/domain/statistics.dart';
import 'features/statistics/reading_activity.dart';
import 'settings.dart';
import 'features/security/security_controller.dart';
import 'features/security/presentation/privacy_gate.dart';

class Omnira extends StatefulWidget {
  const Omnira({
    super.key,
    required this.library,
    this.preferences,
    this.fontRepository,
    this.backdrop,
    this.downloads,
    this.statistics,
    this.storage,
    this.security,
    this.services,
  });
  final LinkedLibrary library;
  final SecurityController? security;
  final BackupDestination? storage;
  final SourceLibrary? downloads;
  final StatisticsRepository? statistics;
  final SharedPreferences? preferences;
  final ReaderFontRepository? fontRepository;
  final ReaderBackdropStore? backdrop;
  final AppServices? services;
  @override
  State<Omnira> createState() => _OmniraState();
}

class _OmniraState extends State<Omnira> with WidgetsBindingObserver {
  final _home = GlobalKey<_HomeState>();
  late bool _started = widget.storage?.completed ?? true;
  late final downloads =
      widget.downloads ??
      createDownloads(
        widget.library,
        downloadNewChapters: () => settings.downloadNewChapters,
      );
  // Resolve the initial device class once. A resize must not reflow an
  // open book by applying another preset over the reader's saved choices.
  bool get _tablet {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    return view != null &&
        view.physicalSize.shortestSide / view.devicePixelRatio >= Space.tablet;
  }

  late final settings = ReadingPreferences(
    widget.preferences,
    tablet: _tablet,
    fontRepository: widget.fontRepository,
    backdrop: widget.backdrop,
    restoreFont: false,
  );
  late final AppServices services =
      widget.services ?? AppServices.create(preferences: widget.preferences);
  late final ReadingActivity? activity = _activity();
  // The theme is built above MaterialApp's Localizations widget.
  late final _systemLocale = LocalizationsResolver(
    supportedLocales: AppStrings.supportedLocales,
    localeListResolutionCallback: AppStrings.resolve,
  );
  // Reader sliders, download preferences and shelf choices all share one
  // notifier. Keep those changes below MaterialApp and its theme animation.
  Record get _appearanceKey => (
    settings.palette,
    settings.languageTag,
    settings.reduceMotion,
    settings.pluginThemeKey,
    services.plugins?.themeOwner(settings.pluginThemeKey),
    settings.hapticsDisabled,
    settings.trueBlackMode,
    settings.materialYou,
    settings.materialYou ? settings.systemAccents : null,
    settings.appFontFamily(settings.appTypeface),
    settings.customToolbarColor,
    settings.customPrimaryColor,
    settings.customSecondaryColor,
  );

  late final _appearance = ValueNotifier<Record>(_appearanceKey);
  late final _themeChanges = Listenable.merge([_appearance, _systemLocale]);
  bool _watchingAccents = false;

  void _pluginAppearanceChanged() {
    if (settings.pluginThemeKey != null) _appearance.value = _appearanceKey;
  }

  // Restoring optional plugins after the first frame should only notify their
  // consumers. Keep the navigator and app theme stable unless a theme is in use.
  Widget _withPlugins(Widget application) {
    final controller = services.plugins;
    Widget provide(Widget child) => PluginScope(
      controller: controller,
      configure: _configurePlugin,
      openSource: _openPluginSource,
      enabled: controller?.enabled ?? const [],
      child: child,
    );

    if (controller == null) return provide(application);
    return ListenableBuilder(
      listenable: controller,
      builder: (_, child) => provide(child!),
      child: application,
    );
  }

  void _settingsChanged() {
    _sourcePrivacyChanged();
    if (_watchingAccents != settings.materialYou) {
      _watchingAccents = settings.materialYou;
      unawaited(
        DeviceDisplay.watchAccents(
          _watchingAccents ? settings.setSystemAccents : null,
        ),
      );
    }
    _appearance.value = _appearanceKey;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settings.addListener(_settingsChanged);
    services.plugins?.addListener(_pluginAppearanceChanged);
    widget.security?.addListener(_sourcePrivacyChanged);
    _settingsChanged();
    if (settings.pluginThemeKey != null) {
      unawaited(services.plugins?.restore());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(services.plugins?.restore());
      });
    }
    if (widget.downloads == null && !settings.incognito) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !settings.incognito) {
          unawaited(
            syncExtractorsIfDue(active: () => mounted && !settings.incognito),
          );
        }
      });
    }
  }

  bool _private = false;
  bool _adultRestricted = false;
  bool _sourceLocked = false;

  void _sourcePrivacyChanged() {
    final restricted = settings.incognito || widget.security?.sealed == true;
    final adult = widget.security?.session.adultLocked == true;
    final locked =
        settings.incognito ||
        widget.security?.ready == false ||
        widget.security?.session.locked == true;
    if ((restricted && !_private) ||
        (adult && !_adultRestricted) ||
        (locked && !_sourceLocked)) {
      _revokeAccess(
        preservePrompt:
            !locked &&
            widget.security?.obscured == true &&
            !(adult && !_adultRestricted),
      );
    }
    _sourceLocked = locked;
    _private = restricted;
    _adultRestricted = adult;
  }

  void _revokeAccess({bool preservePrompt = false}) {
    unawaited(
      revokeTemporarySourceAccess(preservePrompt: preservePrompt)
          .catchError((Object _) {}),
    );
    unawaited(mediaDownloads.suspend().catchError((Object _) {}));
  }

  @override
  void didUpdateWidget(Omnira oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.security != oldWidget.security) {
      oldWidget.security?.removeListener(_sourcePrivacyChanged);
      widget.security?.addListener(_sourcePrivacyChanged);
      _revokeAccess();
      _sourcePrivacyChanged();
    }
  }

  Future<void> _configurePlugin(BuildContext context, PluginKind kind) =>
      switch (kind) {
        PluginKind.theme => showAppearancePreferences(context, settings),
        PluginKind.tts => showAudioStudio(context),
        PluginKind.translation => showTranslationSettings(context),
        PluginKind.timer => showReaderPreferences(context, settings),
        PluginKind.tool => Future<void>.value(),
      };

  Future<void> _openPluginSource(BuildContext context, String sourceId) async {
    final registry = downloads.registry;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    bool active() =>
        context.mounted &&
        mounted &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session &&
        identical(security, SecurityScope.maybeOf(context));
    try {
      await registry.load();
    } catch (_) {
      if (context.mounted && active()) {
        notify(context, context.l10n.sourceHubLoadFailed);
      }
      return;
    }
    if (!context.mounted || !active()) return;
    final home = _home.currentState;
    final item = registry.find(sourceId);
    if (item == null ||
        item.source.extractorOnly ||
        !registry.allows(item.source.adult) ||
        !item.enabled ||
        home == null) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage(sources: [item.source], onSave: home._save),
      ),
    );
  }

  Future<void> _openDownloadedBook(BuildContext context, Book book) =>
      openLibraryBook(
        context,
        book: book,
        library: downloads.library,
        settings: settings,
      );

  void _libraryCleared() {
    if (!mounted) return;
    _revokeAccess();
    downloads.forgetLibrary();
    activity?.forgetLibrary();
    if (speechSupported) {
      unawaited(
        speechRepository.command(SpeechAction.stop).catchError((Object _) {}),
      );
    }
    unawaited(downloads.queue.load().catchError((Object _) {}));
    downloads.covers?.clearCache();
    PaintingBinding.instance.imageCache.clear();
    _home.currentState?._afterClear();
  }

  @override
  void didHaveMemoryPressure() {
    downloads.covers?.clearCache();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  ReadingActivity? _activity() {
    final repo = widget.statistics ?? widget.library;
    return repo is StatisticsRepository
        ? ReadingActivity(
            repo,
            settings,
            onSessionEnded: () {
              if (widget.security?.sealed != true &&
                  !settings.incognito &&
                  settings.trackReading) {
                triggerSilentReadingStatsSync();
              }
            },
          )
        : null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_settingsChanged);
    services.plugins?.removeListener(_pluginAppearanceChanged);
    _appearance.dispose();
    widget.security?.removeListener(_sourcePrivacyChanged);
    _revokeAccess();
    if (_watchingAccents) unawaited(DeviceDisplay.watchAccents(null));
    if (widget.downloads == null) downloads.dispose();
    if (widget.services == null) services.dispose();
    activity?.dispose();
    _systemLocale.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppServicesScope(
    services: services,
    child: StorageScope(
      storage: widget.storage,
      child: DownloadScope(
        downloads: downloads,
        onLibraryCleared: _libraryCleared,
        onOpenBook: _openDownloadedBook,
        child: StatisticsScope(
          activity: activity,
          child: ReadingScope(
            preferences: settings,
            child: _withPlugins(
              ListenableBuilder(
                listenable: _themeChanges,
                child: _started
                    ? ScaffoldMessenger(
                        child: AppUpdateNotice(
                          child: _Home(
                            key: _home,
                            library: widget.library,
                            settings: settings,
                          ),
                        ),
                      )
                    : OnboardingScreen(
                        settings: settings,
                        repository: widget.storage!,
                        onComplete: () => setState(() => _started = true),
                      ),
                builder: (context, home) {
                  final palette = settings.palette;
                  final reduced =
                      settings.reduceMotion ||
                      MediaQuery.disableAnimationsOf(context);
                  final selected = AppStrings.localeFor(settings.languageTag);
                  final locale = selected ?? _systemLocale.locale;
                  final brightness = MediaQuery.platformBrightnessOf(context);
                  return MaterialApp(
                    onGenerateTitle: (context) => context.l10n.appHomeTitle,
                    navigatorKey: challengeNavigatorKey,
                    locale: selected,
                    supportedLocales: AppStrings.supportedLocales,
                    localizationsDelegates: AppStrings.delegates,
                    localeListResolutionCallback: AppStrings.resolve,
                    debugShowCheckedModeBanner: false,
                    theme: ReaderDesign.theme(
                      palette,
                      brightness,
                      pluginScheme: services.plugins?.theme(
                        settings.pluginThemeKey,
                        brightness,
                      ),
                      disableFeedback: settings.hapticsDisabled,
                      locale: locale,
                      trueBlack: settings.trueBlackMode,
                      systemAccents: settings.materialYou
                          ? settings.systemAccents
                          : null,
                      appFamily: settings.appFontFamily(settings.appTypeface),
                      customToolbar: settings.customToolbarColor == null
                          ? null
                          : Color(settings.customToolbarColor!),
                      customPrimary: settings.customPrimaryColor == null
                          ? null
                          : Color(settings.customPrimaryColor!),
                      customSecondary: settings.customSecondaryColor == null
                          ? null
                          : Color(settings.customSecondaryColor!),
                    ),
                    themeAnimationDuration: reduced
                        ? Duration.zero
                        : kThemeAnimationDuration,
                    builder: (context, child) {
                      final frame = IncognitoFrame(child: child!);
                      final screen = reduced
                          ? MediaQuery(
                              data: MediaQuery.of(context)
                                  .copyWith(disableAnimations: true),
                              child: frame,
                            )
                          : frame;
                      final security = widget.security;
                      return security == null
                          ? screen
                          : PrivacyGate(controller: security, child: screen);
                    },
                    home: home,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({super.key, required this.library, required this.settings});
  final LinkedLibrary library;
  final ReadingPreferences settings;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  ReaderTab tab = ReaderTab.library;
  final _sourcesHub = GlobalKey<_SourcesHubState>();
  final _shelf = GlobalKey<LibraryShelfState>();
  int _bookRequest = 0;
  final _shelfReturn = ShelfReturnCache();
  final _updatesPage = GlobalKey<ActivityPageState>();
  final _historyPage = GlobalKey<ActivityPageState>();
  final _updatesScroll = ActivityScrollMemory();
  final _historyScroll = ActivityScrollMemory();
  ({Object token, int? session})? _opening;
  int _shelfRevision = 0;
  StreamSubscription<AppDeepLink>? _deepLinkSub;
  int _linkRequest = 0;
  bool selecting = false;
  bool _activitySearching = false;
  bool _activityBusy = false;
  DateTime? _lastBackAttempt;

  bool get _libraryAtRoot {
    final shelf = _shelf.currentState;
    return tab == ReaderTab.library &&
        !selecting &&
        !_activitySearching &&
        shelf?.handlesBack != true;
  }

  bool importing = false;
  bool updating = false;
  bool _stopUpdate = false;
  Completer<void>? _updatePause;
  VoidCallback? _toggleUpdate;

  void _stopLibraryUpdate() {
    _stopUpdate = true;
    _updatePause?.complete();
    _updatePause = null;
  }

  SecurityController? _refreshOwner;
  int? _refreshSession;
  RefreshReview? _lastReview;
  late final _localIssues = LocalIssueMonitor(
    () =>
        mounted &&
        !widget.settings.incognito &&
        _refreshOwner?.sealed != true &&
        _refreshSession == _refreshOwner?.coverSession,
  );
  List<RefreshProblem> _problems = const [];
  int _refreshFailures = 0;

  void _forgetProblems() {
    _lastReview = null;
    _problems = const [];
    _refreshFailures = 0;
  }

  final _updateProgress = ValueNotifier<double?>(null);
  bool _fontRequested = false;
  DownloadQueue? _watchedDownloads;
  StreamSubscription<void>? _downloadNoticeSub;
  StreamSubscription<void>? _scheduledChanges;
  bool _hadActiveDownloads = false;
  bool _changingDownloads = false;
  late final TranslationNotificationMonitor _translationNotifications =
      TranslationNotificationMonitor(
        service: translationService,
        strings: () => mounted ? context.l10n : null,
        allowed: () =>
            mounted &&
            _refreshOwner?.sealed != true &&
            !widget.settings.incognito,
      );

  Future<void> _refreshDownloadNotice(DownloadQueue queue) async {
    if (!mounted || !identical(queue, _watchedDownloads)) return;
    try {
      await queue.load();
    } on DownloadException {
      // The queue screen retains its existing storage recovery controls.
      await operationNotifications.clear('downloads');
    }
  }

  void _syncDownloadNotifications() {
    final queue = _watchedDownloads;
    if (!mounted || queue == null || _changingDownloads) return;
    final owner = _refreshOwner;
    final session = owner?.coverSession;
    bool current() =>
        mounted &&
        identical(queue, _watchedDownloads) &&
        identical(owner, _refreshOwner) &&
        owner?.coverSession == session &&
        owner?.sealed != true &&
        !widget.settings.incognito;
    if (!current()) {
      unawaited(operationNotifications.clear('downloads'));
      return;
    }
    final s = context.l10n;
    var queued = 0;
    var paused = 0;
    var failed = 0;
    var completed = 0;
    var total = 0;
    var pausedCompleted = 0;
    var pausedTotal = 0;
    var failedCompleted = 0;
    var failedTotal = 0;
    for (final job in queue.jobs) {
      switch (job.state) {
        case DownloadState.queued:
          queued++;
          completed += job.completed;
          total += job.total;
        case DownloadState.paused:
          paused++;
          pausedCompleted += job.completed;
          pausedTotal += job.total;
        case DownloadState.failed:
          failed++;
          failedCompleted += job.completed;
          failedTotal += job.total;
      }
    }
    final revision = queue.revision;
    final state = queued > 0 ? DownloadState.queued : DownloadState.paused;
    Future<bool> change(DownloadAction action) async {
      if (_changingDownloads || !current()) return false;
      _changingDownloads = true;
      try {
        await queue.controlNotice(
          revision: revision,
          state: state,
          action: action,
          current: current,
        );
        if (action == DownloadAction.cancel &&
            queue.jobs.isEmpty &&
            current()) {
          _hadActiveDownloads = false;
          unawaited(operationNotifications.clear('downloads'));
        }
        return true;
      } on DownloadException {
        if (current()) await _refreshDownloadNotice(queue);
        return false;
      } finally {
        _changingDownloads = false;
        if (mounted) _syncDownloadNotifications();
      }
    }

    OperationControls buttons() => OperationControls(
      pause: (label: s.pause, run: () => change(DownloadAction.pause)),
      resume: (label: s.resume, run: () => change(DownloadAction.resume)),
      cancel: (label: s.cancel, run: () => change(DownloadAction.cancel)),
    );
    if (queued > 0) {
      _hadActiveDownloads = true;
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'downloads',
            kind: OperationKind.download,
            status: OperationStatus.running,
            controls: buttons(),
            channel: s.downloads,
            title: s.optionsDownloadRunning,
            detail: total > 0
                ? s.downloadActiveProgress(completed, total)
                : null,
            completed: completed,
            total: total,
          ),
        ),
      );
      return;
    }
    if (paused > 0 && _hadActiveDownloads) {
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'downloads',
            kind: OperationKind.download,
            status: OperationStatus.paused,
            controls: buttons(),
            channel: s.downloads,
            title: s.optionsDownloadRunning,
            detail: pausedTotal > 0
                ? s.downloadPausedProgress(pausedCompleted, pausedTotal)
                : null,
            completed: pausedCompleted,
            total: pausedTotal,
          ),
        ),
      );
      return;
    }
    if (_hadActiveDownloads) {
      _hadActiveDownloads = false;
      if (failed > 0) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'downloads',
              kind: OperationKind.download,
              status: OperationStatus.failed,
              channel: s.downloads,
              title: s.downloads,
              detail: failedTotal > 0
                  ? s.downloadFailedProgress(failedCompleted, failedTotal)
                  : null,
            ),
          ),
        );
      } else {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'downloads',
              kind: OperationKind.download,
              status: OperationStatus.completed,
              channel: s.downloads,
              title: s.optionsDownloadDone,
            ),
          ),
        );
      }
    }
  }

  void _watchDownloads(DownloadQueue? queue) {
    if (identical(_watchedDownloads, queue)) return;
    unawaited(_downloadNoticeSub?.cancel());
    _downloadNoticeSub = null;
    unawaited(_scheduledChanges?.cancel());
    _scheduledChanges = null;
    if (_hadActiveDownloads) {
      unawaited(operationNotifications.clear('downloads'));
    }
    _watchedDownloads = queue;
    _hadActiveDownloads = false;
    if (queue != null) {
      _scheduledChanges = platformNotificationBridge.downloadChanges?.listen(
        (_) => unawaited(_refreshDownloadNotice(queue)),
      );
      _downloadNoticeSub = queue.changes.listen(
        (_) => _syncDownloadNotifications(),
      );
      if (queue.jobs.isNotEmpty) _syncDownloadNotifications();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    if (!identical(_refreshOwner, security) ||
        _refreshSession != security?.coverSession ||
        security?.sealed == true) {
      _forgetProblems();
      _localIssues.resetSession();
      _refreshOwner = security;
      _refreshSession = security?.coverSession;
      if (updating) _stopLibraryUpdate();
      if (_watchedDownloads != null) _syncDownloadNotifications();
      _translationNotifications.sync();
    }
    _localIssues.bind(widget.library);
    final s = context.l10n;
    platformNotificationBridge.useNotificationLabels(
      (
        channel: s.downloads,
        running: s.optionsDownloadRunning,
        done: s.optionsDownloadDone,
        pause: s.downloadPauseAll,
        paused: s.downloadPausedAll,
        resume: s.downloadResumeAll,
        cancel: s.cancelDownload,
      ),
      pause: s.pause,
      paused: s.downloadFilterPaused,
      resume: s.resume,
      cancel: s.cancel,
      backup: s.backupAndRestore,
      createBackup: s.createBackup,
      updateLibrary: s.updateLibrary,
    );
    _watchDownloads(DownloadScope.maybeOf(context)?.queue);
    final fonts = widget.settings.fonts;
    if (_fontRequested || fonts == null || fonts.selected == null) return;
    if (SecurityScope.maybeOf(context)?.sealed == true) return;
    _fontRequested = true;
    // Home is mounted only after setup and unlock. A cover can still arrive
    // before this frame ends or while the previous session's read is pending.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      SecurityController? owner() =>
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier;
      while (mounted && owner()?.sealed != true) {
        final security = owner();
        final session = security?.coverSession;
        bool current() =>
            mounted &&
            identical(owner(), security) &&
            security?.sealed != true &&
            security?.coverSession == session;
        await fonts.restore(current: current);
        if (current()) return;
      }
      _fontRequested = false;
    });
  }

  // The shelf observes its own display preferences. A layout change does
  // not need to rebuild navigation, the root Back policy or the rest of Home.
  Record get _shellPreferences =>
      (widget.settings.confirmExit, widget.settings.incognito);

  Record? _lastPreferences;

  void _preferencesChanged() {
    _localIssues.bind(widget.library);
    if (widget.settings.incognito) _forgetProblems();
    final next = _shellPreferences;
    if (_lastPreferences == next) return;
    if (widget.settings.incognito && updating) _stopLibraryUpdate();
    _syncDownloadNotifications();
    _translationNotifications.sync();
    setState(() => _lastPreferences = next);
  }

  @override
  void didUpdateWidget(_Home oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.library, widget.library) ||
        !identical(oldWidget.settings, widget.settings)) {
      _forgetProblems();
      if (updating) _stopLibraryUpdate();
    }
    if (!identical(oldWidget.settings, widget.settings)) {
      oldWidget.settings.removeListener(_preferencesChanged);
      widget.settings.addListener(_preferencesChanged);
      _fontRequested = false;
    }
    _localIssues.bind(widget.library);
  }

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_preferencesChanged);
    registerAssetLicenses();
    _deepLinkSub = deepLinkChannel.links.listen((link) {
      unawaited(_handleDeepLink(link));
    });
    _translationNotifications.attach();
    unawaited(_openInitialLink());
  }

  Future<void> _openInitialLink() async {
    // Called in initState. Capture the cover session without subscribing yet.
    final owner = context
        .getInheritedWidgetOfExactType<SecurityScope>()
        ?.notifier;
    final session = owner?.coverSession;
    final link = await deepLinkChannel.initialLink();
    if (link == null || !mounted || _linkRequest != 0) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _linkRequest != 0) return;
    if (!identical(owner, SecurityScope.maybeOf(context)) ||
        owner?.coverSession != session) {
      return;
    }
    await _handleDeepLink(link);
  }

  @override
  void dispose() {
    widget.settings.removeListener(_preferencesChanged);
    _localIssues.dispose();
    _shelfReturn.dispose();
    _stopLibraryUpdate();
    _updateProgress.dispose();
    unawaited(_scheduledChanges?.cancel());
    if (_hadActiveDownloads) {
      unawaited(operationNotifications.clear('downloads'));
    }
    unawaited(_downloadNoticeSub?.cancel());
    _downloadNoticeSub = null;
    _watchedDownloads = null;
    _translationNotifications.dispose();
    unawaited(_deepLinkSub?.cancel());
    super.dispose();
  }

  Future<bool> _waitForForeground(bool Function() current) async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) return current();
    final resumed = Completer<bool>();
    final observer = _ResumeObserver(() {
      if (!resumed.isCompleted) resumed.complete(true);
    });
    WidgetsBinding.instance.addObserver(observer);
    final timeout = Timer(const Duration(seconds: 2), () {
      if (!resumed.isCompleted) resumed.complete(false);
    });
    try {
      await resumed.future;
    } finally {
      timeout.cancel();
      WidgetsBinding.instance.removeObserver(observer);
    }
    return current();
  }

  Future<void> _openTtsFromDeepLink(AppDeepLink link, int request) async {
    if (!speechSupported || isListeningPlayerOpen) return;
    bool current() =>
        mounted &&
        request == _linkRequest &&
        SecurityScope.maybeOf(context)?.sealed != true;
    if (!await _waitForForeground(current)) return;
    if (isListeningPlayerOpen) return;
    final playing = speechSequence.playing(speechSequence.latest?.chapterId);
    final bookId = link.bookId ?? playing?.bookId;
    final chapterIndex = link.chapterIndex ?? playing?.chapterIndex ?? 0;
    if (openListeningOnActiveReader(bookId: bookId)) return;
    if (bookId != null) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !current() || isListeningPlayerOpen) return;
      }
      if (!mounted) return;
      await openBookById(
        context,
        library: widget.library,
        id: bookId,
        current: current,
        open: (book, active) => _open(book, chapterIndex, active, true),
      );
      return;
    }
    if (playing != null && mounted) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SpeechSheet(
            chapter: playing,
            repository: speechRepository,
            sequence: speechSequence,
            voiceManager: voiceRepository,
            preferences: listeningPreferences,
            settings: widget.settings,
          ),
        ),
      );
    }
  }

  Future<void> _handleDeepLink(AppDeepLink link) async {
    if (!mounted || !link.isValid) return;
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) return;
    final request = ++_linkRequest;
    switch (link.kind) {
      case DeepLinkKind.book:
      case DeepLinkKind.reader:
        final id = link.bookId;
        if (id == null) return;
        await openBookById(
          context,
          library: widget.library,
          id: id,
          current: () => request == _linkRequest,
          open: (book, current) => _open(book, link.chapterIndex, current),
        );
      case DeepLinkKind.tts:
        await _openTtsFromDeepLink(link, request);
      case DeepLinkKind.settings:
        await showSettings(
          context,
          settings: widget.settings,
          library: widget.library,
          onChanged: _refresh,
          onDiagnostics: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => DiagnosticsPage(library: widget.library),
            ),
          ),
        );
      case DeepLinkKind.community:
        await showCommunityHubPage(context);
      case DeepLinkKind.addRepository:
        await showRepositories(context);
      case DeepLinkKind.oauthCallback:
        // Drive sign-in now completes only through the engine's pending
        // authorization. Never forward or echo a legacy custom-scheme code.
        notify(context, context.l10n.cloudLegacyLink);
      case DeepLinkKind.unknown:
        break;
    }
  }

  bool _canReview(RefreshReview review) =>
      mounted &&
      identical(_lastReview, review) &&
      !updating &&
      !widget.settings.incognito &&
      _refreshOwner?.sealed != true &&
      _refreshSession == _refreshOwner?.coverSession &&
      tab == ReaderTab.updates &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> _openProblem(
    RefreshReview review,
    RefreshProblem problem,
  ) async {
    bool current() => _canReview(review) && review.contains(problem);
    if (!current()) return;
    await openBookById(
      context,
      library: widget.library,
      id: problem.bookId,
      current: current,
      open: (book, active) => _open(book, null, active),
    );
  }

  Future<void> _checkSources([Iterable<int>? bookIds]) =>
      _refreshSources(bookIds: bookIds);

  Future<void> _refreshSources({
    Iterable<int>? bookIds,
    RefreshReview? previous,
    List<RefreshProblem>? retry,
  }) async {
    if (!mounted || updating || _refreshOwner?.sealed == true) return;
    if (previous != null && !_canReview(previous)) return;
    final owner = _refreshOwner;
    final session = _refreshSession;
    final library = widget.library;
    final settings = widget.settings;
    final incognito = settings.incognito;
    final review = incognito ? null : previous ?? RefreshReview();
    bool current() =>
        mounted &&
        identical(owner, _refreshOwner) &&
        session == owner?.coverSession &&
        owner?.sealed != true &&
        identical(library, widget.library) &&
        identical(settings, widget.settings) &&
        settings.incognito == incognito;
    setState(() {
      _forgetProblems();
      updating = true;
      _updateProgress.value = null;
      _stopUpdate = false;
    });
    final noticeStrings = context.l10n;
    int? checked, count;
    OperationControls? controls;
    void publish() {
      if (!current() || _stopUpdate || incognito) return;
      final completed = checked;
      final total = count;
      final paused = _updatePause != null;
      controls ??= OperationControls(
        pause: (
          label: noticeStrings.pause,
          run: () async {
            if (!current() ||
                _stopUpdate ||
                !updating ||
                _updatePause != null) {
              return false;
            }
            _toggleUpdate?.call();
            return true;
          },
        ),
        resume: (
          label: noticeStrings.resume,
          run: () async {
            if (!current() ||
                _stopUpdate ||
                !updating ||
                _updatePause == null) {
              return false;
            }
            _toggleUpdate?.call();
            return true;
          },
        ),
        cancel: (
          label: noticeStrings.cancel,
          run: () async {
            if (!current() || _stopUpdate || !updating) return false;
            setState(_stopLibraryUpdate);
            await operationNotifications.clear('library_update');
            return true;
          },
        ),
      );
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'library_update',
            kind: OperationKind.libraryUpdate,
            status: paused ? OperationStatus.paused : OperationStatus.running,
            channel: noticeStrings.updates,
            title: noticeStrings.updates,
            controls: controls,
            detail: paused
                ? noticeStrings.downloadFilterPaused
                : completed != null && total != null && total > 0
                ? '${noticeStrings.formatNumber(completed)}/${noticeStrings.formatNumber(total)}'
                : null,
            completed: completed,
            total: total,
          ),
        ),
      );
    }

    _toggleUpdate = () {
      if (!current() || _stopUpdate || !updating) return;
      setState(() {
        final wait = _updatePause;
        if (wait == null) {
          _updatePause = Completer<void>();
        } else {
          _updatePause = null;
          wait.complete();
        }
        controls = null;
      });
      publish();
    };
    publish();
    var updateCompleted = false;
    try {
      var skipped = 0;
      final report = await DownloadScope.of(context).refreshAll(
        bookIds: bookIds,
        review: review,
        retry: retry,
        skipped: (count) => skipped = count,
        cancelled: () => !current() || _stopUpdate,
        waitIfPaused: () => _updatePause?.future,
        progress: (current, total) {
          if (!mounted || !updating) return;
          _updateProgress.value = total > 0
              ? (current / total).clamp(0.0, 1.0)
              : null;
          checked = current;
          count = total;
          publish();
        },
      );
      if (!mounted || !current()) return;
      _refresh();
      final s = context.l10n;
      updateCompleted = true;
      if (_stopUpdate || incognito) {
        unawaited(operationNotifications.clear('library_update'));
      } else if (report.failed > 0 && report.checked == report.failed) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'library_update',
              kind: OperationKind.libraryUpdate,
              status: OperationStatus.failed,
              channel: s.updates,
              title: s.appHomeUpdateFailed,
            ),
          ),
        );
      } else if (report.checked > 0 || skipped > 0 || report.failed > 0) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'library_update',
              kind: OperationKind.libraryUpdate,
              status: OperationStatus.completed,
              channel: s.updates,
              title: s.scheduleDone,
              detail: report.added > 0
                  ? s.shelfNewChapters(report.added)
                  : s.noNewChapters,
            ),
          ),
        );
      } else {
        unawaited(operationNotifications.clear('library_update'));
      }
      if (report.checked > 0 ||
          skipped > 0 ||
          report.failed > 0 ||
          _stopUpdate) {
        notify(
          context,
          [
            if (_stopUpdate)
              s.appHomeUpdateStopped
            else if (report.added > 0)
              s.shelfNewChapters(report.added)
            else if (report.checked > report.failed)
              s.noNewChapters,
            if (report.failed > 0) s.shelfTransferFailures(report.failed),
            if (skipped > 0) s.bookUpdateSkipped(s.formatNumber(skipped)),
          ].join('\n'),
        );
      }
    } catch (_) {
      updateCompleted = true;
      if (mounted && current()) {
        final s = context.l10n;
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'library_update',
              kind: OperationKind.libraryUpdate,
              status: OperationStatus.failed,
              channel: s.updates,
              title: s.appHomeUpdateFailed,
            ),
          ),
        );
        notify(context, s.appHomeUpdateFailed);
      } else {
        unawaited(operationNotifications.clear('library_update'));
      }
    } finally {
      _toggleUpdate = null;
      _updatePause?.complete();
      _updatePause = null;
      if (!updateCompleted) {
        unawaited(operationNotifications.clear('library_update'));
      }
      if (mounted) {
        setState(() {
          updating = false;
          if (current() && review != null && review.total > 0) {
            _lastReview = review;
            _refreshFailures = review.total;
            _problems = review.problems;
          }
        });
      }
    }
  }

  void _select(ReaderTab item, {bool keyboard = false}) {
    if (item == tab || _activityBusy) return;
    if (keyboard && !_keyboardNavigationAvailable) return;
    if (selecting && (!keyboard || tab != ReaderTab.library)) return;
    if (SecurityScope.maybeOf(context)?.sealed == true) return;
    setState(() {
      _lastBackAttempt = null;
      _linkRequest++;
      _bookRequest++;
      _opening = null;
      selecting = false;
      _activitySearching = false;
      tab = item;
    });
  }

  Future<void> _shortcut(ReaderTab item) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    if (selecting ||
        _activityBusy ||
        security?.sealed == true ||
        route?.isCurrent != true) {
      return;
    }
    // A semantic action may target a tab that is not selected yet.
    _select(item);
    // A lookup from a previous lock session cannot navigate or block retry.
    final pending = _opening;
    if (pending != null && pending.session == session) return;
    final request = (token: Object(), session: session);
    _opening = request;
    bool current() =>
        mounted &&
        _opening == request &&
        !selecting &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session;

    try {
      switch (item) {
        case ReaderTab.library:
          if (_shelf.currentState == null) {
            await WidgetsBinding.instance.endOfFrame;
          }
          if (current()) await _shelf.currentState?.showFilters();
        case ReaderTab.updates:
          await showDownloads(context);
          if (current()) _refresh();
        case ReaderTab.history:
          await _resumeLast(current);
        case ReaderTab.sources:
          await showSourceSearch(
            context,
            registry: DownloadScope.of(context).registry,
            onSave: _save,
            stillCurrent: current,
          );
        case ReaderTab.more:
          await showSettings(
            context,
            settings: widget.settings,
            library: widget.library,
            onChanged: _refresh,
            onDiagnostics: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => DiagnosticsPage(library: widget.library),
              ),
            ),
          );
      }
    } finally {
      if (_opening == request) _opening = null;
    }
  }

  Future<void> _resumeLast(bool Function() current) async {
    try {
      await resumeLastVisit(
        context,
        library: widget.library,
        current: current,
        open: (book, chapter) => _open(book, chapter, current),
        onMediaReturn: _refresh,
        onSave: _save,
      );
    } catch (_) {
      if (mounted && current()) notify(context, context.l10n.shelfLoadFailed);
    }
  }

  void _afterClear() {
    _bookRequest++;
    _linkRequest++;
    _opening = null;
    selecting = false;
    _activitySearching = false;
    _activityBusy = false;
    _refresh();
  }

  void _refresh() {
    if (!mounted) return;
    _shelfReturn.clear();
    _historyScroll.clear();
    _updatesScroll.clear();
    setState(() {
      _shelfRevision++;
    });
  }

  Future<void> _import({OpdsCatalog? catalog}) async {
    if (importing) return;
    final library = widget.library;
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) return;
    var session = security?.coverSession;
    bool sameLibrary() =>
        mounted &&
        identical(library, widget.library) &&
        identical(
          security,
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        );
    bool current() =>
        sameLibrary() &&
        security?.sealed != true &&
        security?.coverSession == session;
    setState(() => importing = true);
    var changed = false;
    var batch = false;
    final destination = tab;
    final route = ModalRoute.of(context);
    void openImported(Book book) {
      if (!current() || tab != destination || route?.isCurrent != true) return;
      final request = ++_linkRequest;
      final prior = _bookRequest;
      // Category assignment or another window may have changed the record
      // since import. Do not retain picker handles across the lookup.
      unawaited(
        openBookById(
          context,
          library: library,
          id: book.id,
          current: () =>
              current() &&
              tab == destination &&
              route?.isCurrent == true &&
              !selecting &&
              request == _linkRequest &&
              prior == _bookRequest,
          open: (latest, _) => _open(latest),
        ),
      );
    }

    try {
      final Book? book;
      if (catalog != null) {
        book = await showOpdsCatalog(context, catalog);
      } else if (library case final BatchBookImporter picker) {
        Book? chosen;
        var pickAgain = false;
        do {
          pickAgain = false;
          // Each pass needs a new, explicit picker grant. Never retry a
          // consumed document handle or carry the previous opening choice.
          final selection = await picker.pickBooks();
          if (selection == null) return;
          try {
            if (!mounted || !sameLibrary()) return;
            // Opening the system picker itself can background the reader. A
            // choice returned to a locked app needs confirmation after unlock.
            if (security?.sealed == true) {
              final s = context.l10n;
              final proceed = await confirmReaderAction(
                context,
                s.appHomeImportBooks,
                s.appHomeImportConfirm,
                action: s.appHomeImportBooks,
              );
              if (!proceed || !mounted || !sameLibrary()) return;
            }
            session = security?.coverSession;
            if (!current()) return;
            batch = selection.count > 1;
            if (batch) {
              Book? target;
              final imported = await importPickedBooks(
                context,
                selection,
                current: current,
                onOpen: (row) => target = row,
                onPickAgain: () => pickAgain = true,
              );
              if (imported.isNotEmpty) {
                changed = true;
                if (mounted && current()) {
                  await askImportedCategories(context, imported);
                }
              }
              chosen = imported
                  .where((row) => row.id == target?.id)
                  .firstOrNull;
            } else {
              chosen = await selection.importAt(0, current);
            }
          } finally {
            await selection.release();
          }
        } while (pickAgain &&
            current() &&
            tab == destination &&
            route?.isCurrent == true &&
            !selecting);
        book = chosen;
      } else {
        book = await library.importBook();
      }
      if (book == null) return;
      changed = true;
      if (!mounted || !current()) return;
      if (batch) {
        openImported(book);
        return;
      }
      final imported = book;
      await askBookCategory(context, imported);
      if (!mounted || !current()) return;
      final s = context.l10n;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            persist: false,
            content: Text(s.appHomeImported(book.title, book.count)),
            action: SnackBarAction(
              label: s.appHomeSummary,
              onPressed: () {
                if (mounted && current()) {
                  unawaited(
                    showImportSummaryDialog(
                      context,
                      book: imported,
                      onOpen: () => openImported(imported),
                    ),
                  );
                }
              },
            ),
          ),
        );
    } catch (error) {
      if (mounted && sameLibrary() && security?.sealed != true) {
        notify(context, importFailureMessage(context.l10n, error));
      }
    } finally {
      if (mounted) {
        if (changed && sameLibrary()) _refresh();
        setState(() => importing = false);
      }
    }
  }

  Future<void> _save(
    Source source,
    BookDetails details,
    List<RemoteChapter> chapters, {
    CatalogTarget? existing,
  }) async {
    final book = await DownloadScope.of(context)
        .save(source, details, chapters, existing: existing);
    if (mounted && existing == null) await askBookCategory(context, book);
    if (mounted) _refresh();
  }

  Future<void> _open(
    Book book, [
    int? chapter,
    bool Function()? stillCurrent,
    bool openSpeech = false,
  ]) async {
    if (!mounted) return;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    bool active() =>
        mounted &&
        owner?.sealed != true &&
        session == owner?.coverSession &&
        (stillCurrent?.call() ?? (route?.isCurrent == true && !selecting));
    if (!active()) return;
    final request = ++_bookRequest;
    bool current() => request == _bookRequest && active();
    await openLibraryBook(
      context,
      book: book,
      library: widget.library,
      settings: widget.settings,
      chapter: chapter,
      openSpeech: openSpeech,
      stillCurrent: current,
    );
    if (current()) _refresh();
  }

  Future<void> _openFromShelf(Book book, int? lastChapter) async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final request = ++_linkRequest;
    final shelf = _shelf.currentState;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final windows = AppServicesScope.bookWindowsOf(context);
    bool current() =>
        mounted &&
        request == _linkRequest &&
        shelf?.mounted == true &&
        tab == ReaderTab.library &&
        !selecting &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session;

    // Apply this preference only at the shelf. Incoming deep links always
    // resolve in their own window and cannot recursively spawn another one.
    var separate = false;
    if (windows.supported) {
      final store =
          AppServicesScope.maybeOf(context)?.platformSettings ??
          platformSettingsStore;
      try {
        separate = (await store.load()).openBooksInNewWindow;
      } catch (_) {
        // Preferences unavailable: keep local navigation usable.
      }
    }
    if (!current()) return;
    Future<void> open(Book target, int? chapter, bool Function() active) async {
      if (!active()) return;
      if (separate) {
        try {
          if (await windows.openBookWindow(
            bookId: target.id,
            chapter: chapter,
          )) {
            return;
          }
        } catch (_) {
          // A blocked browser window or failed process launch falls back here.
        }
        if (!mounted || !active()) return;
        notify(context, context.l10n.bookNewWindowError);
      }
      await _open(target, chapter, active);
    }

    if (lastChapter == null) return open(book, null, current);
    if (!mounted) return;
    await openBookById(
      context,
      library: widget.library,
      id: book.id,
      current: current,
      open: (latest, active) async {
        if (lastChapter == book.nextChapter) {
          if (latest.nextChapter != lastChapter ||
              latest.sourceId != book.sourceId ||
              latest.fetchedAt != book.fetchedAt) {
            if (mounted && active()) {
              notify(context, context.l10n.catalogChanged);
            }
            return;
          }
          return open(latest, lastChapter, active);
        }
        return open(latest, latest.chapter, active);
      },
    );
  }

  Widget _body() {
    if (tab == ReaderTab.more) {
      return MorePage(
        key: const PageStorageKey(ReaderTab.more),
        library: widget.library,
        settings: widget.settings,
        onChanged: () {
          if (mounted) _refresh();
        },
      );
    }
    if (tab == ReaderTab.sources) {
      return _SourcesHub(key: _sourcesHub, onSave: _save, onChanged: _refresh);
    }
    if (tab == ReaderTab.library) {
      return LibraryShelf(
        key: _shelf,
        returnCache: _shelfReturn,
        library: widget.library,
        revision: _shelfRevision,
        settings: widget.settings,
        open: _openFromShelf,
        onImport: _import,
        onOpds: widget.library is OpdsCatalog
            ? () => _import(catalog: widget.library as OpdsCatalog)
            : null,
        onSelectionChanged: (value) {
          if (mounted && selecting != value) {
            setState(() => selecting = value);
          }
        },
        onRefresh: _checkSources,
        onRefreshBooks: _checkSources,
        onSync: () => showSyncAndBackupConfig(
          context,
          library: widget.library,
          onChanged: _refresh,
        ),
        onSources: () => _select(ReaderTab.sources),
      );
    }
    final review = tab == ReaderTab.updates ? _lastReview : null;
    return BookCoverWindow(
      revision: (widget.library, _shelfRevision),
      settings: widget.settings,
      child: ActivityPage(
        key: tab == ReaderTab.history ? _historyPage : _updatesPage,
        onSave: _save,
        library: widget.library,
        revision: _shelfRevision,
        history: tab == ReaderTab.history,
        scrollMemory: tab == ReaderTab.history
            ? _historyScroll
            : _updatesScroll,
        open: _open,
        onChanged: _refresh,
        onRefresh: _checkSources,
        onRefreshBooks: _checkSources,
        refreshProblems: review == null ? const [] : _problems,
        refreshFailures: review == null ? 0 : _refreshFailures,
        retryRefresh: review == null || updating
            ? null
            : (selected) => _refreshSources(previous: review, retry: selected),
        openRefreshProblem: review == null || updating
            ? null
            : (problem) => _openProblem(review, problem),
        onSelectionChanged: (value) {
          if (mounted && selecting != value) {
            setState(() => selecting = value);
          }
        },
        onBusyChanged: (value) => _activityBusy = value,
        onSearchingChanged: (value) {
          if (mounted && _activitySearching != value) {
            setState(() => _activitySearching = value);
          }
        },
      ),
    );
  }

  bool get _shortcutAvailable => !selecting && _keyboardNavigationAvailable;

  bool get _keyboardNavigationAvailable =>
      mounted &&
      !_activityBusy &&
      !importing &&
      _shelf.currentState?.busy != true &&
      ModalRoute.of(context)?.isCurrent == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  void _focusSearch() {
    if (!_shortcutAvailable) return;
    switch (tab) {
      case ReaderTab.library:
        _shelf.currentState?.openSearch();
      case ReaderTab.updates:
        _updatesPage.currentState?.openSearch();
      case ReaderTab.history:
        _historyPage.currentState?.openSearch();
      case ReaderTab.more || ReaderTab.sources:
        break;
    }
  }

  Future<void> _openCommandPalette() async {
    if (!_shortcutAvailable) return;
    final library = widget.library;
    final settings = widget.settings;
    final incognito = settings.incognito;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final adultLocked = security?.session.adultLocked;
    bool current() =>
        mounted &&
        identical(widget.library, library) &&
        identical(widget.settings, settings) &&
        settings.incognito == incognito &&
        identical(
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
          security,
        ) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        security?.session.adultLocked == adultLocked &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!current()) return;
    final s = context.l10n;
    final shortcuts = showKeyboardHints(context);
    final actions = <CommandAction>[
      for (final item in ReaderTab.values)
        CommandAction(
          title: item.title(s),
          icon: item.icon,
          shortcut: shortcuts
              ? homeShortcut(context, '${item.index + 1}')
              : null,
          category: s.appHomeNavigate,
          onSelected: () => _select(item),
        ),
      CommandAction(
        title: s.appHomeImportBooks,
        icon: Icons.folder_open_rounded,
        shortcut: shortcuts ? homeShortcut(context, 'O') : null,
        category: s.appHomeTools,
        onSelected: _import,
      ),
      if (!incognito)
        CommandAction(
          title: s.continueReading,
          icon: Icons.auto_stories_outlined,
          category: s.appHomeTools,
          onSelected: () => _shortcut(ReaderTab.history),
        ),
      if (!incognito)
        CommandAction(
          title: s.videoOffline,
          icon: Icons.offline_pin_outlined,
          category: s.appHomeTools,
          onSelected: () =>
              showDownloads(context, initialTab: DownloadsTab.media),
        ),
      CommandAction(
        title: s.videoPlayer,
        subtitle: s.videoLocal,
        icon: Icons.video_library_outlined,
        category: s.appHomeTools,
        onSelected: () => Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => const VideoPlayerPage.local()),
        ),
      ),
      CommandAction(
        title: s.settings,
        icon: Icons.settings_outlined,
        category: s.appHomeTools,
        onSelected: () => showSettings(
          context,
          settings: widget.settings,
          library: widget.library,
          onChanged: _refresh,
          onDiagnostics: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => DiagnosticsPage(library: widget.library),
            ),
          ),
        ),
      ),
      CommandAction(
        title: s.appHomeStudio,
        subtitle: s.appHomeStudioHint,
        icon: Icons.graphic_eq_rounded,
        category: s.appHomeTools,
        onSelected: () => showAudioStudio(context),
      ),
      CommandAction(
        title: s.appHomeStorage,
        subtitle: s.appHomeStorageHint,
        icon: Icons.cleaning_services_outlined,
        category: s.appHomeTools,
        onSelected: () async {
          await showStorageCleanup(
            context,
            onDiagnostics: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => DiagnosticsPage(library: library),
              ),
            ),
          );
          if (current()) _refresh();
        },
      ),
      CommandAction(
        title: s.downloads,
        icon: Icons.download_outlined,
        category: s.appHomeTools,
        onSelected: () async {
          await showDownloads(context);
          if (current()) _refresh();
        },
      ),
      CommandAction(
        title: s.appHomeTranslation,
        icon: Icons.translate_rounded,
        category: s.appHomeTools,
        onSelected: () => showTranslationSettings(context),
      ),
      CommandAction(
        title: s.appHomeRepositories,
        icon: Icons.dns_outlined,
        category: s.appHomeTools,
        onSelected: () => showRepositories(context),
      ),
      if (shortcuts)
        CommandAction(
          title: s.appHomeShortcuts,
          icon: Icons.keyboard_rounded,
          shortcut: homeShortcut(context, '/'),
          category: s.help,
          onSelected: () => showKeyboardShortcutsDialog(context),
        ),
      CommandAction(
        title: s.appHomeGold,
        icon: Icons.palette_outlined,
        category: s.theme,
        onSelected: () => widget.settings.update(palette: Palette.gold),
      ),
      CommandAction(
        title: s.appHomeInk,
        icon: Icons.contrast_rounded,
        category: s.theme,
        onSelected: () => widget.settings.update(palette: Palette.ink),
      ),
      CommandAction(
        title: s.appHomeDark,
        icon: Icons.dark_mode_outlined,
        category: s.theme,
        onSelected: () => widget.settings.update(palette: Palette.night),
      ),
    ];
    const size = 32;
    Future<CommandPage> searchBooks(
      String query, {
      bool archived = false,
    }) async {
      if (!current()) return const CommandPage([]);
      final view = ShelfView();
      final snapshot = await library.queryShelf(
        archived ? view.archive : view,
        search: s.appHomeBook.toLowerCase() == query.toLowerCase() ? '' : query,
        limit: size,
      );
      if (!current()) return const CommandPage([]);
      final ids = snapshot.ids;
      final includeArchive = !archived && snapshot.libraryCount > ids.length;
      CommandPage page(List<Book> books, int offset) {
        Future<CommandPage> next() async {
          if (!current()) return const CommandPage([]);
          if (offset >= ids.length) return searchBooks(query, archived: true);
          final end = (offset + size).clamp(0, ids.length);
          final batch = await library.shelfPage(ids.sublist(offset, end));
          if (!current()) return const CommandPage([]);
          return page(batch, end);
        }

        return CommandPage([
          for (final book in books)
            CommandAction(
              title: book.title,
              subtitle: book.author.isEmpty
                  ? s.appHomeChapters(book.count)
                  : book.author,
              icon: Icons.auto_stories_outlined,
              category: s.appHomeBook,
              onSelected: () => _open(book, null, current),
            ),
        ], next: offset < ids.length || includeArchive ? next : null);
      }

      return page(snapshot.items, snapshot.items.length);
    }

    await showCommandPalette(
      context,
      actions: actions,
      search: searchBooks,
      policy: Listenable.merge([settings, security]),
      active: current,
    );
  }

  @override
  Widget build(BuildContext context) {
    _lastPreferences = _shellPreferences;
    final size = MediaQuery.sizeOf(context);
    final wide =
        size.width >= Space.rail || (size.width >= 540 && size.height < 460);
    final navigation = selecting
        ? null
        : ReaderNavigation(
            key: ValueKey(SecurityScope.maybeOf(context)?.coverSession),
            selected: tab,
            onSelect: _select,
            onShortcut: _shortcut,
            rail: wide,
          );
    // Library handles its own selection and search. Other root tabs return
    // there on Back, unless the privacy gate is covering this navigator.
    // When confirmExit is enabled, pressing Back twice within 2 s exits from
    // the root Library view.
    // Capture who owns this Back attempt. The nested handler may clear
    // search or selection before the shell's callback runs.
    final activityHandlesBack = selecting || _activitySearching;
    var body = PopScope<Object?>(
      canPop: tab == ReaderTab.library
          ? !widget.settings.confirmExit
          : activityHandlesBack,
      onPopInvokedWithResult: (popped, _) {
        if (popped || !mounted) return;
        if (SecurityScope.maybeOf(context)?.sealed == true) return;
        if (tab == ReaderTab.library) {
          if (!widget.settings.confirmExit || !_libraryAtRoot) return;
          final now = DateTime.now();
          final last = _lastBackAttempt;
          if (last == null ||
              now.difference(last) > const Duration(seconds: 2)) {
            _lastBackAttempt = now;
            notify(context, context.l10n.optionsConfirmExitPrompt);
          } else {
            _lastBackAttempt = null;
            unawaited(SystemNavigator.pop());
          }
          return;
        }
        if (activityHandlesBack || _activityBusy) return;
        if (tab == ReaderTab.sources &&
            _sourcesHub.currentState?.closeSearch() == true) {
          return;
        }
        _select(ReaderTab.library);
      },
      child: PersonalSyncSchedule(
        onChanged: _refresh,
        child: ReaderTabTransition(selected: tab, child: _body()),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        for (final command in [false, true]) ...{
          SingleActivator(
            LogicalKeyboardKey.keyK,
            control: !command,
            meta: command,
          ): _openCommandPalette,
          SingleActivator(
            LogicalKeyboardKey.keyO,
            control: !command,
            meta: command,
          ): () {
            if (_shortcutAvailable) unawaited(_import());
          },
          if (tab == ReaderTab.library ||
              tab == ReaderTab.updates ||
              tab == ReaderTab.history)
            SingleActivator(
              LogicalKeyboardKey.keyF,
              control: !command,
              meta: command,
            ): _focusSearch,
          if (showKeyboardHints(context))
            SingleActivator(
              LogicalKeyboardKey.slash,
              control: !command,
              meta: command,
            ): () {
              if (_shortcutAvailable) {
                unawaited(showKeyboardShortcutsDialog(context));
              }
            },
          for (final item in ReaderTab.values)
            SingleActivator(
              const [
                LogicalKeyboardKey.digit1,
                LogicalKeyboardKey.digit2,
                LogicalKeyboardKey.digit3,
                LogicalKeyboardKey.digit4,
                LogicalKeyboardKey.digit5,
              ][item.index],
              control: !command,
              meta: command,
            ): () =>
                _select(item, keyboard: true),
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                if (wide && navigation != null) ...[
                  navigation,
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: Space.maxWidth,
                      ),
                      child: Column(
                        children: [
                          if (importing) const LoadingBar(),
                          if (updating)
                            Padding(
                              padding: Space.gutter,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: ValueListenableBuilder<double?>(
                                      valueListenable: _updateProgress,
                                      builder: (_, progress, _) =>
                                          LoadingBar(value: progress),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: _updatePause == null
                                        ? context.l10n.pause
                                        : context.l10n.resume,
                                    icon: Icon(
                                      _updatePause == null
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                    ),
                                    onPressed: _stopUpdate
                                        ? null
                                        : _toggleUpdate,
                                  ),
                                  TextButton(
                                    onPressed: _stopUpdate
                                        ? null
                                        : () => setState(_stopLibraryUpdate),
                                    child: Text(context.l10n.appHomeStopUpdate),
                                  ),
                                ],
                              ),
                            ),
                          Expanded(child: body),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: wide ? null : navigation,
        ),
      ),
    );
  }
}

/// IReader-style segmented Installed / Available Sources hub with pill toggle,
/// count badges, and top-right Search, Refresh, and More actions.
class _SourcesHub extends StatefulWidget {
  const _SourcesHub({super.key, required this.onSave, required this.onChanged});
  final VoidCallback onChanged;
  final SaveSelection onSave;

  @override
  State<_SourcesHub> createState() => _SourcesHubState();
}

class _SourcesHubState extends State<_SourcesHub> {
  late final _registry = DownloadScope.of(context).registry;
  int _tab = 0;
  bool _searching = false;
  final _search = TextEditingController();
  int _refreshTick = 0;
  bool _refreshing = false;
  // Only retain reviewed listings while browsing the same unlocked session.
  ({List<AvailableSourceItem> items, bool adult, Object pins, Object session})?
  _available;

  bool closeSearch() {
    if (!_searching) return false;
    _search.clear();
    setState(() => _searching = false);
    return true;
  }

  Future<void> _globalSearch() async {
    if (ModalRoute.isCurrentOf(context) != true ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage.global(onSave: widget.onSave),
      ),
    );
    if (!mounted) return;
    widget.onChanged();
    if (_tab == 0) await _load(refresh: true);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    if (refresh) {
      if (_refreshing ||
          _tab != 0 ||
          ModalRoute.isCurrentOf(context) != true ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return;
      }
      setState(() => _refreshing = true);
    }
    try {
      // SourcesPage reads the local health snapshot. Replacing the registry
      // here would invalidate pending install and online search reviews.
      await _registry.load();
      if (!mounted) return;
      setState(() {
        if (refresh && _tab == 0) _refreshTick++;
      });
    } catch (_) {
      // The installed view owns the initial error and retry action.
      if (refresh && mounted) {
        notify(context, context.l10n.sourceHubRefreshFailed);
      }
    } finally {
      if (refresh && mounted) setState(() => _refreshing = false);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _browseSettings() async {
    final pins = sourceRepositories.pins;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(context.l10n.sourceBrowseSettings)),
          body: SafeArea(
            child: SourcesPage(
              discover: false,
              registry: _registry,
              onSave: widget.onSave,
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (_tab == 0) {
      await _load(refresh: true);
    } else if (!identical(pins, sourceRepositories.pins)) {
      setState(() => _refreshTick++);
    }
  }

  void _selectTab(int index, {bool repositoryAdded = false}) {
    if (!mounted || (index == _tab && !repositoryAdded)) return;
    setState(() {
      // A query for an installed source must not silently narrow the catalog.
      _search.clear();
      if (repositoryAdded) {
        _searching = false;
        _available = null;
        _refreshTick++;
      }
      _tab = index;
    });
  }

  Future<void> _openRepositories() async {
    final pins = sourceRepositories.pins;
    await showRepositories(context, onSave: widget.onSave);
    if (mounted && (_tab == 0 || !identical(pins, sourceRepositories.pins))) {
      setState(() => _refreshTick++);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _buildHub);

  Widget _buildHub(BuildContext context, BoxConstraints bounds) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final refresh = IconButton(
      tooltip: strings.sourceHubRefresh,
      icon: const Icon(Icons.refresh_rounded),
      onPressed: _refreshing ? null : () => _load(refresh: true),
    );
    // A landscape keyboard can leave less room than the toolbar and tabs
    // alone. Keep the search field, its close action and the results usable.
    final showTabs = !_searching || bounds.maxHeight >= 4 * Space.target;

    Widget segment(int index, String label, int? count) {
      final active = _tab == index;
      final ink = active ? colors.onPrimary : colors.onSurface;
      return Expanded(
        child: Semantics(
          container: true,
          button: true,
          selected: active,
          label: count == null
              ? label
              : strings.sourceInstallNamedCount(label, count),
          child: Material(
            color: active ? colors.primary : Colors.transparent,
            borderRadius: Space.control,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 120),
            child: InkWell(
              borderRadius: Space.control,
              onTap: () => _selectTab(index),
              child: ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: LayoutBuilder(
                    builder: (context, box) => Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (box.maxWidth >= 148 &&
                            MediaQuery.textScalerOf(context).scale(14) <
                                20) ...[
                          Icon(
                            index == 0
                                ? Icons.check_rounded
                                : Icons.download_rounded,
                            color: ink,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: ink,
                            ),
                          ),
                        ),
                        if (count != null) ...[
                          const SizedBox(width: 6),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: ink.withValues(alpha: .12),
                              borderRadius: Space.pill,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 3,
                              ),
                              child: Text(
                                count > 99
                                    ? strings.sourceOver99
                                    : strings.formatNumber(count),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: ink,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return StreamBuilder<void>(
      stream: _registry.changes,
      builder: (context, _) {
        final security = SecurityScope.maybeOf(context);
        final session = (security, security?.coverSession);
        final available = _available;
        final catalog =
            available != null &&
                security?.sealed != true &&
                available.session == session &&
                available.adult == _registry.allows(true) &&
                identical(available.pins, sourceRepositories.pins)
            ? available.items
            : null;
        final header = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: HomeToolbar(
                    strings.browse,
                    controller: _search,
                    hint: _tab == 0
                        ? strings.sourceHubSearchInstalled
                        : strings.sourceHubSearchAvailable,
                    onClose: _searching ? closeSearch : null,
                    onSearch: (_) => setState(() {}),
                    actions: [
                      IconButton.filledTonal(
                        tooltip: strings.globalSearch,
                        icon: const Icon(Icons.travel_explore_rounded),
                        onPressed: _globalSearch,
                      ),
                      IconButton(
                        tooltip: strings.sourceHubSearch,
                        icon: const Icon(Icons.search_rounded),
                        onPressed: () => setState(() => _searching = true),
                      ),
                      if (_tab == 0 && !_searching) refresh,
                      PopupMenuButton<String>(
                        tooltip: strings.sourceHubOptions,
                        icon: const Icon(Icons.more_vert_rounded),
                        onSelected: (value) {
                          if (value == 'settings') unawaited(_browseSettings());
                          if (value == 'migrate') {
                            unawaited(
                              showLinkedBookMigration(
                                context,
                                DownloadScope.of(context),
                                onChanged: widget.onChanged,
                              ),
                            );
                          }
                          if (value == 'repos') unawaited(_openRepositories());
                          if (value == 'add' || value == 'repository') {
                            unawaited(
                              openSourceSetup(
                                context,
                                local: value == 'add',
                                registry: _registry,
                                onSave: widget.onSave,
                                onRepositoryAdded: () =>
                                    _selectTab(1, repositoryAdded: true),
                              ),
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'settings',
                            child: Text(strings.sourceBrowseSettings),
                          ),
                          PopupMenuItem(
                            value: 'migrate',
                            child: Text(strings.sourceMigrateFrom),
                          ),
                          PopupMenuItem(
                            value: 'repository',
                            child: Text(strings.repositoryAdd),
                          ),
                          PopupMenuItem(
                            value: 'repos',
                            child: Text(strings.sourceInstallRepositories),
                          ),
                          PopupMenuItem(
                            value: 'add',
                            child: Text(strings.sourceHubAddFile),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // HomeToolbar wraps actions on narrow screens, but replaces
                // them with the editor during a search.
                if (_tab == 0 && _searching) refresh,
              ],
            ),
            if (showTabs)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: Space.card,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      children: [
                        segment(
                          0,
                          strings.sourceHubInstalled,
                          _registry.catalogCount,
                        ),
                        segment(1, strings.sourceHubAvailable, catalog?.length),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
        // Closing search restores the tabs before the keyboard finishes
        // moving. A persistent privacy banner further reduces this space.
        // Keep the same editor and list mounted while the insets change.
        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: bounds.maxHeight >= 3 * Space.target
                    ? bounds.maxHeight - Space.target
                    : bounds.maxHeight,
              ),
              child: SingleChildScrollView(primary: false, child: header),
            ),
            Expanded(
              child: _tab == 0
                  ? SourcesPage(
                      key: const ValueKey('sources-discover'),
                      discover: true,
                      onRepositoryAdded: () =>
                          _selectTab(1, repositoryAdded: true),
                      onShowAvailable: () => _selectTab(1),
                      registry: _registry,
                      refreshSignal: _refreshTick,
                      searchQuery: _search.text,
                      onSave: widget.onSave,
                    )
                  : AvailableSourcesView(
                      key: ValueKey(('sources-available', session)),
                      registry: _registry,
                      onSave: widget.onSave,
                      searchQuery: _search.text,
                      refreshSignal: _refreshTick,
                      initialCatalog: catalog,
                      onClearSearch: closeSearch,
                      onCatalogChanged: (items) {
                        if (!mounted || _tab != 1) return;
                        setState(() {
                          _available = items == null || items.isEmpty
                              ? null
                              : (
                                  items: items,
                                  adult: _registry.allows(true),
                                  pins: sourceRepositories.pins,
                                  session: session,
                                );
                        });
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this.onResumed);

  final VoidCallback onResumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResumed();
  }
}
