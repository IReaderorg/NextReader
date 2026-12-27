import '../features/sources/domain/saved_media.dart';
import 'wire.dart' as wire;

SavedMedia mapSavedMedia(wire.WasmSavedMedia row) => (
  id: row.id,
  sourceId: row.sourceId,
  url: Uri.parse(row.bookUrl),
  title: row.title,
  kind: row.kind,
  hasPosition: row.positionRevision > 0,
  positionRevision: row.positionRevision,
);
