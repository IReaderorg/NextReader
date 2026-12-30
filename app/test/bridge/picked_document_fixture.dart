import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

final class PickedDocumentFixture extends PlatformFile {
  PickedDocumentFixture(
    this.stream, {
    this.name = 'copy.pb',
    this.size,
    this.blob,
  });
  final Stream<Uint8List> stream;
  final int? size;
  final String? blob;

  @override
  final String name;
  @override
  Uri get uri => Uri.parse(blob ?? 'content://fixture/copy');
  @override
  Never get xFile => fail('Unexpected file conversion');
  @override
  int? lengthSync() => size;
  @override
  Future<int?> length() async => null;
  @override
  Future<Uint8List> readAsBytes() async => fail('Unbounded read');
  @override
  Stream<Uint8List> readAsByteStream() => stream;
}
