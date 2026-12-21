import 'data/art_generation.dart';
import 'domain/art_generation.dart';

export 'data/art_generation.dart' show saveGeneratedArtwork;
export 'domain/art_generation.dart';

ArtworkGenerator createArtworkGenerator() => EngineArtworkGenerator();
