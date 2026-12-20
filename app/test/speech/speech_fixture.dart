import 'package:nextreader/features/speech/domain/audio_studio.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

final class SpeechProfileFixture implements AudioStudioStore {
  SpeechProfileFixture([
    this.current = const SpeechProfiles(items: [], revision: 0),
  ]);
  SpeechProfiles current;
  SpeechIssue? fail;
  Future<SpeechProfiles> Function()? onLoad;
  final revisions = <int>[];

  @override
  Future<SpeechProfiles> load() => onLoad?.call() ?? Future.value(current);

  SpeechProfiles _update(
    int expected,
    List<AudioEngineProfile> items,
    String? active,
  ) {
    revisions.add(expected);
    if (fail case final issue?) {
      throw SynthesisFailure('fixture', 'private record', issue);
    }
    return current = SpeechProfiles(
      items: items,
      activeId: active,
      revision: expected + 1,
    );
  }

  @override
  Future<SpeechProfiles> save(
    AudioEngineProfile profile, {
    required int expectedRevision,
  }) async {
    return _update(expectedRevision, [
      for (final item in current.items)
        if (item.id != profile.id) item,
      AudioEngineProfile(
        id: profile.id.isEmpty ? 'saved-1' : profile.id,
        name: profile.name,
        server: profile.server,
      ),
    ], current.activeId);
  }

  @override
  Future<SpeechProfiles> select(
    String? id, {
    required int expectedRevision,
  }) async => _update(expectedRevision, current.items, id);

  @override
  Future<SpeechProfiles> delete(
    String id, {
    required int expectedRevision,
  }) async => _update(
    expectedRevision,
    current.items.where((item) => item.id != id).toList(),
    current.activeId == id ? null : current.activeId,
  );
}

final class SpeechProbeFixture implements SpeechProbe {
  final calls = <(SpeechServer, String)>[];
  final drafts = <SpeechServer>[];
  int cancellations = 0;
  Future<WaveMetadata> Function()? onProbe;
  Future<SpeechServer> Function(SpeechServer)? onValidate;
  @override
  Future<SpeechServer> validate(SpeechServer server) async {
    drafts.add(server);
    return await onValidate?.call(server) ?? server;
  }

  @override
  Future<WaveMetadata> probe(SpeechServer server, String sample) async {
    calls.add((server, sample));
    return await onProbe?.call() ??
        const WaveMetadata(
          sampleRate: 24000,
          channels: 1,
          bitsPerSample: 16,
          bytes: 24044,
          durationSeconds: 0.5,
        );
  }

  @override
  void cancel() => cancellations++;
}
