import 'dart:typed_data';

enum ArtGenerationFailure { invalid, provider, image, busy, cancelled, save }

typedef GeneratedArtwork = ({Uint8List bytes, String model, String prompt});

typedef ArtworkModel = ({
  String provider,
  String address,
  String id,
  String label,
  bool requiresKey,
  bool discoverable,
});

abstract interface class ArtworkGenerator {
  Future<List<ArtworkModel>> models();
  Future<List<ArtworkModel>> availableModels({
    required String secret,
    required bool approved,
  });
  Future<String> prompt({
    required String address,
    required String character,
    required String book,
    required String style,
    required String input,
  });

  Future<Uint8List> submit({
    required String address,
    required String model,
    required String prompt,
    required String secret,
  });
  void cancel();
}
