import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_backdrop.dart';

Future<Uint8List> paperSample({bool inverse = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var y = 0; y < 5; y++) {
    for (var x = 0; x < 5; x++) {
      if (x == 2 && y == 2) continue;
      final light = (x + y).isEven != inverse;
      canvas.drawRect(
        Rect.fromLTWH(x * 20.0, y * 20.0, 20, 20),
        Paint()..color = light ? Colors.white : Colors.black,
      );
    }
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(100, 100);
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class BackdropFixture implements ReaderBackdropStore {
  @override
  BackdropAccess access = BackdropAccess.native;
  String? current;
  Uint8List? bytes, picked;
  int checks = 0, picks = 0, prepares = 0;
  final reads = <String>[];
  final writes = <(String?, Uint8List)>[];
  final removes = <String>[];
  Future<void>? waitForPicker;
  Future<void>? waitForWrite;
  Future<Uint8List>? waitForRead;
  Object? revisionError, readError, pickError, writeError;
  @override
  Future<String?> revision() async {
    checks++;
    // The adapter waits for already approved writes before returning a revision.
    await waitForWrite;
    if (revisionError != null) throw revisionError!;
    return current;
  }

  @override
  Future<Uint8List> read(String revision) async {
    reads.add(revision);
    if (current != revision) throw BackdropIssue.conflict;
    if (readError != null) throw readError!;
    if (waitForRead case final wait?) return wait;
    return bytes!;
  }

  @override
  Future<Uint8List?> pickAndPrepare({
    required Future<bool> Function() canPrepare,
  }) async {
    picks++;
    final selection = picked;
    await waitForPicker;
    if (selection == null || !await canPrepare()) return null;
    prepares++;
    if (pickError != null) throw pickError!;
    return selection;
  }

  @override
  Future<String> replace(
    String? expectedRevision,
    Uint8List canonicalPng,
  ) async {
    writes.add((expectedRevision, canonicalPng));
    await waitForWrite;
    if (current != expectedRevision) throw BackdropIssue.conflict;
    if (writeError != null) throw writeError!;
    bytes = canonicalPng;
    return current = 'chosen-${writes.length}';
  }

  @override
  Future<void> remove(String expectedRevision) async {
    removes.add(expectedRevision);
    if (current != expectedRevision) throw BackdropIssue.conflict;
    if (writeError != null) throw writeError!;
    current = null;
    bytes = null;
  }
}

Finder paperControl(String name) => find.byKey(Key('reader-backdrop-$name'));

Future<void> waitForPaper(WidgetTester tester, String name) async {
  // The actual Flutter image decoder finishes outside the widget test clock.
  for (var i = 0; i < 80 && paperControl(name).evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(paperControl(name), findsOneWidget);
}
