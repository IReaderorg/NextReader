import '../domain/voices.dart';

const webVoiceUnavailable = 'speech.voice';

/// Values read together from one browser voice. Keep a missing service flag
/// distinct from both true (local) and false (network).
final class WebVoiceInfo {
  const WebVoiceInfo({
    required this.uri,
    required this.name,
    required this.tag,
    required this.localService,
    this.preferred = false,
  });

  final String uri;
  final String name;
  final String tag;
  final bool? localService;
  final bool preferred;

  // A name can equal another entry's URI. Never resolve one as the other.
  String get _id => uri.isEmpty ? 'name:$name' : 'uri:$uri';
  String get _label => name.isEmpty ? uri : name;
  String get _tag => tag.isEmpty ? 'und' : tag;

  DeviceVoice get _device => DeviceVoice(
    id: _id,
    name: _label,
    tag: _tag,
    language: _tag,
    online: localService != true,
    installed: true,
  );

  bool matches(DeviceVoice voice) =>
      voice.installed &&
      _id == voice.id &&
      _label == voice.name &&
      _tag == voice.tag &&
      _tag == voice.language &&
      localService == !voice.online;
}

/// A snapshot of one getVoices() result. Keep the original indices separate
/// from the picker sort order. The dispatch path builds a fresh snapshot.
final class WebSpeechVoices {
  WebSpeechVoices(List<WebVoiceInfo> entries) {
    final seen = <String>{};
    String? preferredTag;
    for (var index = 0; index < entries.length; index++) {
      final item = entries[index];
      if (item.preferred && item.tag.isNotEmpty) preferredTag ??= item.tag;
      if (item.uri.trim().isEmpty && item.name.trim().isEmpty) continue;
      final id = item._id;
      // Even an unknown or unusable duplicate invalidates the first entry.
      if (!seen.add(id)) {
        _rows.remove(id);
        continue;
      }
      if (item.localService == null) continue;
      _rows[id] = (index: index, info: item);
    }
    WebVoiceInfo? fallback;
    for (final row in _rows.values) {
      final item = row.info;
      if (item.localService != true) continue;
      if (item.preferred) {
        fallback = item;
        break;
      }
      if (preferredTag == null || item.tag == preferredTag) {
        fallback ??= item;
      }
    }
    localDefault = fallback?._device;
  }

  final _rows = <String, ({int index, WebVoiceInfo info})>{};
  late final DeviceVoice? localDefault;

  List<DeviceVoice> get voices =>
      _rows.values.map((r) => r.info._device).toList()..sort(
        (a, b) => a.language == b.language
            ? a.label.compareTo(b.label)
            : a.language.compareTo(b.language),
      );

  DeviceVoice? local(String id) {
    final info = _rows[id]?.info;
    return info != null && info.localService == true ? info._device : null;
  }

  int? indexOf(DeviceVoice approved) {
    final row = _rows[approved.id];
    return row != null && row.info.matches(approved) ? row.index : null;
  }
}
