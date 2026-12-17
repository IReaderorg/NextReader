/// Capabilities for platforms that allow choosing a speech engine before play.
abstract interface class VoiceRepository {
  Future<VoiceCatalog> voiceCatalog(String engine);
  Future<void> chooseVoice(String engine, DeviceVoice voice);
  Future<void> installVoices(String engine);
}

class DeviceVoice {
  const DeviceVoice({
    required this.id,
    required this.language,
    required this.tag,
    required this.online,
    required this.installed,
    this.name,
  });
  final String id;
  final String? name;
  final String language;
  final String tag;
  final bool online;
  final bool installed;
  String get label => name ?? id;
}

class VoiceCatalog {
  const VoiceCatalog({
    required this.engines,
    required this.engine,
    required this.voices,
    this.canInstall = false,
  });
  final Map<String, String> engines;
  final String engine;
  final List<DeviceVoice> voices;
  final bool canInstall;

  Iterable<DeviceVoice> filtered({
    String query = '',
    String? tag,
    bool offlineOnly = false,
  }) {
    final key = query.trim().toLowerCase();
    return voices.where(
      (voice) =>
          (!offlineOnly || !voice.online) &&
          (tag == null || voice.tag == tag) &&
          (key.isEmpty ||
              '${voice.label} ${voice.tag} ${voice.language}'
                  .toLowerCase()
                  .contains(key)),
    );
  }
}
