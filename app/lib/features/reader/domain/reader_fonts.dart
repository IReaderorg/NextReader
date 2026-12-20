import 'dart:convert';

import 'reader_font.dart';

/// A locally chosen face is separate from other reader options so a settings
/// change while the file chooser is open cannot undo a successful import.
final class ReaderFonts {
  ReaderFonts({
    required this._files,
    required this._persist,
    required Object? record,
    required this._changed,
  }) : _selected = _decode(record);

  final ReaderFontRepository _files;
  final Future<void> Function(String?) _persist;
  final void Function() _changed;
  ReaderFont? _selected, _active;
  bool _busy = false;

  FontCatalog? get catalog =>
      _files is FontCatalog ? _files as FontCatalog : null;

  ReaderFont? get selected => _selected;
  ReaderFont? get active => _active;
  bool get busy => _busy;

  static ReaderFont? _decode(Object? record) {
    if (record is! String || record.length > 1024) return null;
    try {
      return ReaderFont.restore(jsonDecode(record));
    } on FormatException {
      return null;
    }
  }

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_busy) throw const ReaderFontFailure();
    _busy = true;
    _changed();
    try {
      return await action();
    } on ReaderFontFailure {
      rethrow;
    } on Object catch (error) {
      throw ReaderFontFailure(ReaderFontOperation.selection, error);
    } finally {
      _busy = false;
      _changed();
    }
  }

  /// No family name from preferences reaches a renderer until the file has
  /// been rechecked. Keep the choice visible for removal if activation fails.
  Future<void> restore({bool Function()? current}) async {
    final previous = _selected;
    if (previous == null || _active != null || _busy) return;
    await _run(() async {
      try {
        await _files.activate(previous, current: current);
        if (current?.call() != false) _active = previous;
      } on Object {
        _active = null;
      }
    });
  }

  Future<bool> choose() => _run(() async {
    final ReaderFont? face;
    try {
      face = await _files.importFont();
    } on ReaderFontFailure catch (error) {
      // A renderer can reject a valid file after the store published it.
      // Keep the previous selection and reclaim the staged copy.
      if (error.operation == ReaderFontOperation.register) {
        await _files.collect(_selected);
      }
      rethrow;
    }
    if (face == null) return false;
    final store = catalog;
    if (store != null) {
      await _preserveImport(face);
      await store.keep(face);
      await _commit(face.asSaved());
    } else {
      await _commit(face);
    }
    return true;
  });

  Future<void> _preserveImport(ReaderFont face) async {
    final prior = _selected;
    if (prior != null &&
        !prior.saved &&
        prior.digest != face.digest &&
        _active != null) {
      await catalog?.keep(prior);
    }
  }

  Future<void> use(ReaderFont face) => _run(() async {
    await _preserveImport(face);
    await _files.activate(face);
    await _commit(face);
  });

  Future<void> forget(ReaderFont face) => _run(() async {
    if (_selected?.digest == face.digest) await _commit(null);
    if (face.saved) await catalog?.forget(face);
  });

  Future<void> remove() => _run(() => _commit(null));

  Future<void> _commit(ReaderFont? next) async {
    final prior = _selected;
    try {
      await _persist(next == null ? null : jsonEncode(next.encode()));
      _selected = next;
      _active = next;
    } finally {
      // On failure the old pointer stays live. On success a crash before
      // cleanup can leave an unused file, never a dangling preference.
      if (prior?.saved == false || next?.saved == false || catalog == null) {
        await _files.collect(_selected);
      }
    }
  }
}
