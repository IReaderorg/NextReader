import 'dart:async';

import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/domain/reader_fonts.dart';

class _Repository implements ReaderFontRepository {
  final kept = <ReaderFont?>[];
  bool broken = false;
  bool rejected = false;
  ReaderFont? next;
  Completer<void>? pause;
  @override
  Future<ReaderFont?> importFont() async {
    if (pause != null) await pause!.future;
    if (rejected) throw const ReaderFontFailure(ReaderFontOperation.register);
    return next;
  }

  @override
  Future<void> activate(ReaderFont face, {bool Function()? current}) async {
    if (broken) throw const ReaderFontFailure();
  }

  @override
  Future<void> collect(ReaderFont? face) async => kept.add(face);
}

void _assert(bool valid) {
  if (!valid) throw StateError('Unexpected font session state.');
}

Future<void> _reject(Future<void> Function() run) async {
  try {
    await run();
  } on ReaderFontFailure {
    return;
  }
  throw StateError('Expected font operation to be rejected.');
}

Future<void> exerciseFontSession() async {
  final old = ReaderFont.restore({
    'digest': '0' * 64,
    'size': 42,
    'name': 'First',
  })!;
  final fresh = ReaderFont.restore({
    'digest': '1' * 64,
    'size': 54,
    'name': 'Second',
  })!;
  final files = _Repository();
  String? record;
  bool fail = false;
  int events = 0;
  ReaderFonts make() => ReaderFonts(
    files: files,
    record: record,
    changed: () => events++,
    persist: (value) async {
      if (fail) throw StateError('No storage');
      record = value;
    },
  );
  final font = make();
  _assert(!font.busy && font.selected == null);
  _assert(!await font.choose());
  _assert(record == null && files.kept.isEmpty);
  files.next = old;
  _assert(await font.choose() && font.active == old && files.kept.last == old);
  final restored = make();
  _assert(restored.active == null && restored.selected?.name == old.name);
  await restored.restore();
  _assert(restored.active?.digest == old.digest);
  files.broken = true;
  final invalid = make();
  await invalid.restore();
  _assert(invalid.active == null && invalid.selected != null && !invalid.busy);
  files.next = fresh;
  files.rejected = true;
  final previousRecord = record;
  final previousCollections = files.kept.length;
  await _reject(font.choose);
  _assert(
    files.kept.length == previousCollections + 1 && files.kept.last == old,
  );
  _assert(
    font.active == old && font.selected == old && record == previousRecord,
  );
  files.rejected = false;
  fail = true;
  await _reject(font.choose);
  _assert(font.active == old && files.kept.last == old);
  await _reject(font.remove);
  _assert(font.selected == old);
  fail = false;
  files.pause = Completer<void>();
  final future = font.choose();
  _assert(font.busy);
  await _reject(font.remove);
  files.pause!.complete();
  _assert(await future && font.active == fresh && files.kept.last == fresh);
  await font.remove();
  _assert(
    font.selected == null &&
        record == null &&
        files.kept.last == null &&
        events > 0,
  );
  record = 'not JSON';
  _assert(make().selected == null);
  record = 'x' * 1200;
  _assert(make().selected == null);
}

Future<void> main() => exerciseFontSession();
