import '../../../bridge/wire.dart' as wire;
import '../domain/source.dart';

wire.WasmSourceSelection wasmSelection(Source source) =>
      wire.WasmSourceSelection(
        sourceId: source.id,
        expectedSha256: source.sha256,
        expectedOrigins: source.effectiveOrigins,
        expectedCoverOrigins: source.coverOrigins,
      );
