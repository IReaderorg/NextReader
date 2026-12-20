// Pure-Dart settings for OS Notifications, Background Download Scheduling,
// Mobile Lifecycle policies, and Desktop Multi-Window preferences.

final class PlatformAutomationSettings {
  const PlatformAutomationSettings({
    this.downloadProgressNotifications = true,
    this.downloadCompleteNotifications = true,
    this.ttsMediaNotifications = true,
    this.chapterUpdateAlerts = false,
    this.quietHoursEnabled = false,
    this.quietStartHour = 22,
    this.quietEndHour = 7,
    this.backgroundDownloadScheduling = true,
    this.backgroundSchedulingApproved = false,
    this.backgroundUpdateIntervalHours = 12,
    this.wifiOnlyDownloads = true,
    this.chargingOnlyBackground = false,
    this.pauseOnLowBattery = true,
    this.openBooksInNewWindow = false,
    this.resumeTasksOnForeground = true,
  });

  final bool downloadProgressNotifications;
  final bool downloadCompleteNotifications;
  final bool ttsMediaNotifications;
  final bool chapterUpdateAlerts;
  final bool quietHoursEnabled;
  final int quietStartHour;
  final int quietEndHour;
  final bool backgroundDownloadScheduling;
  // Earlier versions stored an inert scheduling preference.
  final bool backgroundSchedulingApproved;
  final int backgroundUpdateIntervalHours;
  final bool wifiOnlyDownloads;
  final bool chargingOnlyBackground;
  final bool pauseOnLowBattery;
  final bool openBooksInNewWindow;
  final bool resumeTasksOnForeground;

  bool isQuietAt(int hour24) {
    if (!quietHoursEnabled) return false;
    final h = hour24 % 24;
    if (quietStartHour < quietEndHour) {
      return h >= quietStartHour && h < quietEndHour;
    }
    return h >= quietStartHour || h < quietEndHour;
  }

  PlatformAutomationSettings copyWith({
    bool? downloadProgressNotifications,
    bool? downloadCompleteNotifications,
    bool? ttsMediaNotifications,
    bool? chapterUpdateAlerts,
    bool? quietHoursEnabled,
    int? quietStartHour,
    int? quietEndHour,
    bool? backgroundDownloadScheduling,
    bool? backgroundSchedulingApproved,
    int? backgroundUpdateIntervalHours,
    bool? wifiOnlyDownloads,
    bool? chargingOnlyBackground,
    bool? pauseOnLowBattery,
    bool? openBooksInNewWindow,
    bool? resumeTasksOnForeground,
  }) => PlatformAutomationSettings(
    downloadProgressNotifications:
        downloadProgressNotifications ?? this.downloadProgressNotifications,
    downloadCompleteNotifications:
        downloadCompleteNotifications ?? this.downloadCompleteNotifications,
    ttsMediaNotifications: ttsMediaNotifications ?? this.ttsMediaNotifications,
    chapterUpdateAlerts: chapterUpdateAlerts ?? this.chapterUpdateAlerts,
    quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
    quietStartHour: quietStartHour ?? this.quietStartHour,
    quietEndHour: quietEndHour ?? this.quietEndHour,
    backgroundDownloadScheduling:
        backgroundDownloadScheduling ?? this.backgroundDownloadScheduling,
    backgroundSchedulingApproved:
        backgroundSchedulingApproved ?? this.backgroundSchedulingApproved,
    backgroundUpdateIntervalHours:
        backgroundUpdateIntervalHours ?? this.backgroundUpdateIntervalHours,
    wifiOnlyDownloads: wifiOnlyDownloads ?? this.wifiOnlyDownloads,
    chargingOnlyBackground:
        chargingOnlyBackground ?? this.chargingOnlyBackground,
    pauseOnLowBattery: pauseOnLowBattery ?? this.pauseOnLowBattery,
    openBooksInNewWindow: openBooksInNewWindow ?? this.openBooksInNewWindow,
    resumeTasksOnForeground:
        resumeTasksOnForeground ?? this.resumeTasksOnForeground,
  );

  Map<String, Object?> toJson() => {
    'downloadProgressNotifications': downloadProgressNotifications,
    'downloadCompleteNotifications': downloadCompleteNotifications,
    'ttsMediaNotifications': ttsMediaNotifications,
    'chapterUpdateAlerts': chapterUpdateAlerts,
    'quietHoursEnabled': quietHoursEnabled,
    'quietStartHour': quietStartHour,
    'quietEndHour': quietEndHour,
    'backgroundDownloadScheduling': backgroundDownloadScheduling,
    'backgroundSchedulingApproved': backgroundSchedulingApproved,
    'backgroundUpdateIntervalHours': backgroundUpdateIntervalHours,
    'wifiOnlyDownloads': wifiOnlyDownloads,
    'chargingOnlyBackground': chargingOnlyBackground,
    'pauseOnLowBattery': pauseOnLowBattery,
    'openBooksInNewWindow': openBooksInNewWindow,
    'resumeTasksOnForeground': resumeTasksOnForeground,
  };

  static PlatformAutomationSettings fromJson(Object? raw) {
    if (raw is! Map) return const PlatformAutomationSettings();
    final start = raw['quietStartHour'];
    final end = raw['quietEndHour'];
    final interval = raw['backgroundUpdateIntervalHours'];
    return PlatformAutomationSettings(
      downloadProgressNotifications:
          raw['downloadProgressNotifications'] != false,
      downloadCompleteNotifications:
          raw['downloadCompleteNotifications'] != false,
      ttsMediaNotifications: raw['ttsMediaNotifications'] != false,
      chapterUpdateAlerts: raw['chapterUpdateAlerts'] == true,
      quietHoursEnabled: raw['quietHoursEnabled'] == true,
      quietStartHour: start is int ? start.clamp(0, 23) : 22,
      quietEndHour: end is int ? end.clamp(0, 23) : 7,
      backgroundDownloadScheduling:
          raw['backgroundDownloadScheduling'] != false,
      backgroundSchedulingApproved: raw['backgroundSchedulingApproved'] == true,
      backgroundUpdateIntervalHours: interval is int
          ? interval.clamp(0, 168)
          : 12,
      wifiOnlyDownloads: raw['wifiOnlyDownloads'] != false,
      chargingOnlyBackground: raw['chargingOnlyBackground'] == true,
      pauseOnLowBattery: raw['pauseOnLowBattery'] != false,
      openBooksInNewWindow: raw['openBooksInNewWindow'] == true,
      resumeTasksOnForeground: raw['resumeTasksOnForeground'] != false,
    );
  }
}

typedef DownloadAlertLabels = ({
  String channel,
  String running,
  String done,
  String pause,
});

abstract interface class PlatformSettingsStore {
  Future<PlatformAutomationSettings> load();
  Future<void> save(PlatformAutomationSettings settings);
}

abstract interface class MultiWindowOpener {
  bool get supported;
  Future<bool> openBookWindow({required int bookId, int? chapter});
}
