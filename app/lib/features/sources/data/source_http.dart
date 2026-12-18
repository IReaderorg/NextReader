import 'dart:typed_data';

import '../../../shared/data/bounded_bytes.dart';
import '../domain/source.dart';

Future<Uint8List> readBounded(Stream<List<int>> stream, int limit) =>
    readBoundedBytes(
      stream,
      maxBytes: limit,
      overflow: const SourceFailure('File exceeds the size limit.'),
    );
